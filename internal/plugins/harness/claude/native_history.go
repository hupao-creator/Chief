package claude

import (
	"context"
	"encoding/json"
	"path/filepath"
	"strings"

	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/internal/platform/nativehistory"
)

func (*Harness) NativeHistoryIdentity(state json.RawMessage) string {
	var binding struct {
		ID string `json:"primarySessionId"`
	}
	_ = json.Unmarshal(state, &binding)
	return binding.ID
}

func (h *Harness) SampleNativeTasks(ctx context.Context, req plugin.NativeHistoryRequest) ([]string, error) {
	env, err := h.resolveEnvironment(ctx)
	if err != nil {
		return nil, err
	}
	root := nonempty(env["CLAUDE_CONFIG_DIR"], filepath.Join(env["HOME"], ".claude"))
	if !filepath.IsAbs(root) {
		root = filepath.Join(req.Cwd, root)
	}
	files, err := nativehistory.JSONL(ctx, filepath.Join(root, "projects"), plugin.NativeHistoryCandidates)
	if err != nil {
		return nil, err
	}
	var tasks []string
	var partial error
	sessions := 0
	for _, path := range files {
		id := strings.TrimSuffix(filepath.Base(path), ".jsonl")
		if strings.HasPrefix(id, "agent-") || req.Owned(id) {
			continue
		}
		var recent []string
		owned := false
		err := nativehistory.ReadJSONL(ctx, path, func(line []byte) {
			var row struct {
				Type, Entrypoint, SessionID, AgentID, UserType                                string
				IsSidechain, IsMeta, IsVisibleInTranscriptOnly, IsCompactSummary, IsSynthetic bool
				Message                                                                       struct {
					Role    string
					Content json.RawMessage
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
			if row.Type != "user" || row.Message.Role != "user" || row.IsSidechain || row.AgentID != "" || row.IsMeta ||
				row.IsVisibleInTranscriptOnly || row.IsCompactSummary || row.IsSynthetic ||
				(row.UserType != "" && row.UserType != "external") ||
				(len(row.ToolUseResult) != 0 && string(row.ToolUseResult) != "null") || row.SourceToolAssistantUUID != "" {
				return
			}
			text := claudeHistoryText(row.Message.Content)
			if text = plugin.NativeTaskExcerpt(text); text != "" {
				recent = append(recent, text)
				if len(recent) > plugin.NativeHistoryTasksPerSession {
					recent = recent[1:]
				}
			}
		})
		if err != nil {
			partial = err
			continue
		}
		if !owned && len(recent) != 0 {
			tasks = append(tasks, recent...)
			sessions++
			if sessions == plugin.NativeHistorySessions {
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
