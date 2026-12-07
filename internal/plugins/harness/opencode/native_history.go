package opencode

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/internal/platform/sqlite"
)

func (*Harness) NativeHistoryIdentities(state json.RawMessage) []string {
	var binding struct {
		ID string `json:"nativeSessionId"`
	}
	_ = json.Unmarshal(state, &binding)
	return []string{binding.ID}
}

func (h *Harness) SampleNativeTasks(ctx context.Context, req plugin.NativeHistoryRequest) ([]plugin.NativeTask, error) {
	env, err := hostEnvironment(ctx, h.host)
	if err != nil {
		return nil, err
	}
	path := nativeDatabasePath(env)
	if path == ":memory:" {
		return nil, nil
	}
	if _, err := os.Stat(path); errors.Is(err, os.ErrNotExist) {
		return nil, nil
	} else if err != nil {
		return nil, err
	}
	db, err := sqlite.Open(path, true)
	if err != nil {
		return nil, err
	}
	defer db.Close()
	if err := db.Exec("PRAGMA busy_timeout=200; PRAGMA trusted_schema=OFF; BEGIN"); err != nil {
		return nil, err
	}
	tables, err := db.Query("SELECT name FROM sqlite_master WHERE type='table' AND name IN ('session_v2', 'session_message', 'session', 'message', 'part')")
	if err != nil {
		return nil, err
	}
	names := map[string]bool{}
	for _, row := range tables {
		if name, ok := row["name"].(string); ok {
			names[name] = true
		}
	}
	schemas := []historySchema{}
	if names["session_v2"] && names["session_message"] {
		schemas = append(schemas, historySchema{
			sessions:  "SELECT id, fork_session_id AS origin FROM session_v2 WHERE parent_id IS NULL ORDER BY time_updated DESC, id LIMIT ?",
			ownership: "SELECT 1 FROM session_message WHERE session_id=? AND type='user' AND (" + chiefMetadata + ") LIMIT 1",
			prompts:   "SELECT seq AS boundary, substr(json_extract(data,'$.text'),1,700) AS text FROM session_message WHERE session_id=? AND type='user' AND json_valid(data) ORDER BY seq DESC LIMIT 8",
			reply: `SELECT json_extract(data,'$.model.providerID') AS provider, json_extract(data,'$.model.id') AS model,
                json_extract(data,'$.time.created') AS used FROM (
                    SELECT type,data FROM session_message WHERE session_id=? AND seq>? AND type IN ('user','assistant','synthetic')
                    ORDER BY seq LIMIT 1
                ) WHERE type='assistant' AND json_valid(data) AND json_extract(data,'$.error') IS NULL`,
		})
	}
	if names["session"] && names["message"] && names["part"] {
		schemas = append(schemas, historySchema{
			sessions:  "SELECT id FROM session WHERE parent_id IS NULL ORDER BY time_updated DESC, id LIMIT ?",
			ownership: "SELECT 1 FROM message WHERE session_id=? AND (" + chiefMetadata + ") LIMIT 1",
			prompts:   "SELECT id AS boundary FROM message WHERE session_id=? AND json_valid(data) AND json_extract(data,'$.role')='user' ORDER BY time_created DESC, id DESC LIMIT 8",
			parts:     "SELECT substr(json_extract(data,'$.text'),1,700) AS text FROM part WHERE session_id=? AND message_id=? AND json_valid(data) AND json_extract(data,'$.type')='text' AND coalesce(json_extract(data,'$.synthetic'),0)=0 AND coalesce(json_extract(data,'$.ignored'),0)=0 ORDER BY id LIMIT 8",
			reply: `SELECT json_extract(data,'$.providerID') AS provider, json_extract(data,'$.modelID') AS model,
                coalesce(json_extract(data,'$.time.created'),time_created) AS used FROM message WHERE session_id=? AND json_valid(data) AND json_extract(data,'$.role')='assistant'
                AND json_extract(data,'$.parentID')=? AND json_extract(data,'$.error') IS NULL ORDER BY time_created, id LIMIT 1`,
		})
	}
	if len(schemas) == 0 {
		return nil, errors.New("unsupported OpenCode native database schema")
	}

	var tasks []plugin.NativeTask
	var partial error
	seen := map[string]bool{}
	sessions := 0
	for _, schema := range schemas {
		rows, err := db.Query(schema.sessions, plugin.NativeHistoryCandidates/len(schemas))
		if err != nil {
			partial = err
			continue
		}
		for _, row := range rows {
			if err := ctx.Err(); err != nil {
				return tasks, err
			}
			id, _ := row["id"].(string)
			origin, _ := row["origin"].(string)
			if id == "" || seen[id] || req.Owned(id) || (origin != "" && req.Owned(origin)) {
				continue
			}
			seen[id] = true
			markers, err := db.Query(schema.ownership, id)
			if err != nil {
				partial = err
				continue
			}
			if len(markers) > 0 {
				continue
			}
			recent, err := schema.read(db, id)
			if err != nil {
				partial = err
				continue
			}
			if len(recent) != 0 {
				tasks = append(tasks, recent...)
				sessions++
				if sessions == plugin.NativeHistorySessions {
					return tasks, partial
				}
			}
		}
	}
	return tasks, partial
}

const chiefMetadata = `CASE WHEN json_valid(data) THEN
	json_extract(data,'$.metadata.chiefExecutionId') IS NOT NULL OR
	json_extract(data,'$.metadata.mokuseiExecutionId') IS NOT NULL OR
	json_extract(data,'$.metadata.openagentExecutionId') IS NOT NULL END`

type historySchema struct{ sessions, ownership, prompts, parts, reply string }

func (schema historySchema) read(db *sqlite.DB, session string) ([]plugin.NativeTask, error) {
	rows, err := db.Query(schema.prompts, session)
	if err != nil {
		return nil, err
	}
	var recent []plugin.NativeTask
	for _, row := range rows {
		text, _ := row["text"].(string)
		if schema.parts != "" {
			parts, err := db.Query(schema.parts, session, row["boundary"])
			if err != nil {
				return nil, err
			}
			for _, part := range parts {
				value, _ := part["text"].(string)
				if excerpt := plugin.NativeTaskExcerpt(value); excerpt != "" {
					text += excerpt + "\n"
				}
			}
		}
		if text = plugin.NativeTaskExcerpt(text); text != "" {
			task := plugin.NativeTask{Text: text}
			replies, err := db.Query(schema.reply, session, row["boundary"])
			if err != nil {
				return recent, err
			}
			if len(replies) != 0 {
				reply := replies[0]
				provider, _ := reply["provider"].(string)
				id, _ := reply["model"].(string)
				ms, _ := reply["used"].(int64)
				if provider != "" && id != "" && ms > 0 {
					task.NativeModelUse = plugin.NativeModelUse{Model: model.DispatchModel{Provider: provider, Model: id}, UsedAt: time.UnixMilli(ms)}
				}
			}
			recent = append(recent, task)
			if len(recent) == plugin.NativeHistoryTasksPerSession {
				break
			}
		}
	}
	return recent, nil
}
