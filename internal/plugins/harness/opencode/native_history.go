package opencode

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"time"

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
			sessions:  "SELECT id, time_updated, fork_session_id AS origin FROM session_v2 WHERE parent_id IS NULL ORDER BY time_updated DESC, id",
			ownership: "SELECT 1 FROM session_message WHERE session_id=? AND type='user' AND (" + chiefMetadata + ") LIMIT 1",
			prompts:   "SELECT seq AS boundary, coalesce(json_extract(data,'$.time.created'),time_created) AS sent, substr(json_extract(data,'$.text'),1,700) AS text FROM session_message WHERE session_id=? AND type='user' AND json_valid(data)",
			reply: `SELECT json_extract(data,'$.model.providerID') AS provider, json_extract(data,'$.model.id') AS model, json_extract(data,'$.model.variant') AS variant, json_extract(data,'$.agent') AS agent,
                json_extract(data,'$.time.created') AS used FROM (
                    SELECT type,data FROM session_message WHERE session_id=? AND seq>? AND type IN ('user','assistant','synthetic')
                    ORDER BY seq LIMIT 1
                ) WHERE type='assistant' AND json_valid(data) AND json_extract(data,'$.error') IS NULL`,
		})
	}
	if names["session"] && names["message"] && names["part"] {
		schemas = append(schemas, historySchema{
			sessions:  "SELECT id, time_updated FROM session WHERE parent_id IS NULL ORDER BY time_updated DESC, id",
			ownership: "SELECT 1 FROM message WHERE session_id=? AND (" + chiefMetadata + ") LIMIT 1",
			prompts:   "SELECT id AS boundary, coalesce(json_extract(data,'$.time.created'),time_created) AS sent FROM message WHERE session_id=? AND json_valid(data) AND json_extract(data,'$.role')='user'",
			parts:     "SELECT substr(json_extract(data,'$.text'),1,700) AS text FROM part WHERE session_id=? AND message_id=? AND json_valid(data) AND json_extract(data,'$.type')='text' AND coalesce(json_extract(data,'$.synthetic'),0)=0 AND coalesce(json_extract(data,'$.ignored'),0)=0 ORDER BY id LIMIT 8",
			reply: `SELECT json_extract(data,'$.providerID') AS provider, json_extract(data,'$.modelID') AS model, json_extract(data,'$.variant') AS variant, json_extract(data,'$.agent') AS agent,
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
	for _, schema := range schemas {
		rows, err := db.Query(schema.sessions)
		if err != nil {
			partial = err
			continue
		}
		for _, row := range rows {
			if err := ctx.Err(); err != nil {
				return tasks, err
			}
			updated, _ := row["time_updated"].(int64)
			if updated > 0 && req.Window.Earlier(time.UnixMilli(updated)) {
				break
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
			recent, err := schema.read(ctx, db, id, req.Window)
			if err != nil {
				partial = err
				continue
			}
			if len(recent) != 0 {
				tasks = append(tasks, recent...)
				if len(tasks) >= plugin.NativeHistorySampleSize {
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

func (schema historySchema) read(ctx context.Context, db *sqlite.DB, session string, window *plugin.NativeHistoryWindow) ([]plugin.NativeTask, error) {
	var recent []plugin.NativeTask
	from := " FROM (" + schema.prompts + ")"
	for offset := 0; ; offset += plugin.NativeHistorySampleSize {
		if err := ctx.Err(); err != nil {
			return recent, err
		}
		rows, err := db.Query("SELECT *"+from+" WHERE sent>? AND sent<=? ORDER BY sent DESC,boundary DESC LIMIT ? OFFSET ?",
			session, window.After.UnixMilli(), window.Through.UnixMilli(), plugin.NativeHistorySampleSize, offset)
		if err != nil {
			return recent, err
		}
		for _, row := range rows {
			ms, _ := row["sent"].(int64)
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
				task := plugin.NativeTask{Text: text, SentAt: time.UnixMilli(ms)}
				replies, err := db.Query(schema.reply, session, row["boundary"])
				if err != nil {
					return recent, err
				}
				if len(replies) != 0 {
					reply := replies[0]
					provider, _ := reply["provider"].(string)
					id, _ := reply["model"].(string)
					ms, _ := reply["used"].(int64)
					if provider != "" && id != "" {
						variant, _ := reply["variant"].(string)
						agent, _ := reply["agent"].(string)
						task.Configuration = plugin.NativeTaskConfiguration{Provider: provider, Model: id, Variant: variant, Agent: agent}
						if ms > 0 {
							task.UsedAt = time.UnixMilli(ms)
						}
					}
				}
				recent = append(recent, task)
				if len(recent) == plugin.NativeHistorySampleSize {
					return recent, nil
				}
			}
		}
		if len(rows) < plugin.NativeHistorySampleSize {
			break
		}
	}
	earlier, err := db.Query("SELECT max(sent) AS sent"+from+" WHERE sent>0 AND sent<=?", session, window.After.UnixMilli())
	if err == nil && len(earlier) > 0 {
		if ms, ok := earlier[0]["sent"].(int64); ok {
			window.Earlier(time.UnixMilli(ms))
		}
	}
	return recent, err
}
