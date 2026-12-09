package claude

import (
	"context"
	"encoding/json"
	"path/filepath"
	"strings"
	"time"

	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/internal/platform/nativehistory"
)

func (*Harness) NativeHistoryIdentities(state json.RawMessage) []string {
	type forkSource struct {
		ID string `json:"sourceSessionId"`
	}
	var binding struct {
		Primary string `json:"primarySessionId"`
		Turns   []struct {
			ID string `json:"nativeSessionId"`
		}
		PendingFork forkSource `json:"pendingFork"`
		ForkHistory forkSource `json:"forkHistory"`
	}
	if json.Unmarshal(state, &binding) != nil {
		return nil
	}
	// Older Chief records can retain only a per-turn binding or a fork's
	// source. Only these native IDs cross the exclusion boundary.
	ids := make([]string, 0, 3)
	seen := map[string]bool{"": true}
	add := func(id string) {
		if !seen[id] {
			seen[id] = true
			ids = append(ids, id)
		}
	}
	add(binding.Primary)
	for _, turn := range binding.Turns {
		add(turn.ID)
	}
	add(binding.PendingFork.ID)
	add(binding.ForkHistory.ID)
	return ids
}

func (h *Harness) SampleNativeTasks(ctx context.Context, req plugin.NativeHistoryRequest) ([]plugin.NativeTask, error) {
	env, err := h.resolveEnvironment(ctx)
	if err != nil {
		return nil, err
	}
	root := nonempty(env["CLAUDE_CONFIG_DIR"], filepath.Join(env["HOME"], ".claude"))
	if !filepath.IsAbs(root) {
		root = filepath.Join(req.Cwd, root)
	}
	files, err := nativehistory.JSONL(ctx, filepath.Join(root, "projects"))
	if err != nil {
		return nil, err
	}
	var tasks []plugin.NativeTask
	var partial error
	for _, file := range files {
		if req.Window.Earlier(file.Updated) {
			break
		}
		path := file.Path
		id := strings.TrimSuffix(filepath.Base(path), ".jsonl")
		if strings.HasPrefix(id, "agent-") || req.Owned(id) {
			continue
		}
		type request struct {
			uuid string
			task plugin.NativeTask
		}
		var recent []request
		attachmentParents := map[string]string{}
		owned := false
		err := nativehistory.ReadJSONL(ctx, path, func(line []byte) {
			var row struct {
				Type, Entrypoint, SessionID, AgentID, UserType, UUID, ParentUUID              string
				Timestamp, Effort, PerTurnEffort                                              json.RawMessage
				IsAPIErrorMessage                                                             bool
				IsSidechain, IsMeta, IsVisibleInTranscriptOnly, IsCompactSummary, IsSynthetic bool
				Message                                                                       struct {
					Role, Model string
					Content     json.RawMessage
				}
				ToolUseResult           json.RawMessage
				SourceToolAssistantUUID string
			}
			if json.Unmarshal(line, &row) != nil || row.SessionID != id {
				return
			}
			entry := strings.ToLower(row.Entrypoint)
			if strings.Contains(entry, "chief") || strings.Contains(entry, "mokusei") || strings.Contains(entry, "openagent") {
				owned = true
			}
			if row.IsSidechain || row.AgentID != "" || row.IsMeta || row.IsVisibleInTranscriptOnly || row.IsCompactSummary || row.IsSynthetic ||
				(row.UserType != "" && row.UserType != "external") {
				return
			}
			// Claude inserts attachments between the request and its reply.
			// Follow only their parent IDs; a new user or sidechain cannot
			// carry a model observation back to a different task.
			parent := row.ParentUUID
			if original, ok := attachmentParents[parent]; ok {
				parent = original
			}
			if row.Type == "attachment" && row.UUID != "" && parent != "" {
				attachmentParents[row.UUID] = parent
				return
			}
			if row.Type == "assistant" && row.Message.Role == "assistant" && !row.IsAPIErrorMessage && row.ParentUUID != "" && row.Message.Model != "" {
				var at time.Time
				_ = json.Unmarshal(row.Timestamp, &at)
				var effort string
				_ = json.Unmarshal(row.PerTurnEffort, &effort)
				if effort == "" {
					_ = json.Unmarshal(row.Effort, &effort)
				}
				for i := range recent {
					if recent[i].uuid == parent {
						recent[i].task.NativeModelUse = plugin.NativeModelUse{
							Configuration: plugin.NativeTaskConfiguration{Model: row.Message.Model, Effort: effort}, UsedAt: at}
					}
				}
				return
			}
			if row.Type != "user" || row.Message.Role != "user" ||
				(len(row.ToolUseResult) != 0 && string(row.ToolUseResult) != "null") || row.SourceToolAssistantUUID != "" {
				return
			}
			text := claudeHistoryText(row.Message.Content)
			var sent time.Time
			_ = json.Unmarshal(row.Timestamp, &sent)
			if text = plugin.NativeTaskExcerpt(text); text != "" && req.Window.Includes(sent) {
				recent = append(recent, request{uuid: row.UUID, task: plugin.NativeTask{Text: text, SentAt: sent}})
				if len(recent) > plugin.NativeHistorySampleSize {
					recent = recent[1:]
				}
			}
		})
		if err != nil {
			partial = err
			continue
		}
		if !owned && len(recent) != 0 {
			for _, entry := range recent {
				tasks = append(tasks, entry.task)
			}
			if len(tasks) >= plugin.NativeHistorySampleSize {
				break
			}
		}
	}
	return tasks, partial
}

func claudeHistoryText(raw json.RawMessage) string {
	var text string
	if json.Unmarshal(raw, &text) == nil {
		return text
	}
	var blocks []struct{ Type, Text string }
	if json.Unmarshal(raw, &blocks) != nil {
		return ""
	}
	var texts []string
	for _, block := range blocks {
		switch block.Type {
		case "text":
			if text := plugin.NativeTaskExcerpt(block.Text); text != "" {
				texts = append(texts, text)
			}
		case "tool_result", "tool_use":
			return ""
		}
	}
	return strings.Join(texts, "\n")
}
