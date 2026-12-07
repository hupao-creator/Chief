package agy

import (
	"context"
	"encoding/json"
	"errors"
	"path/filepath"
	"strings"

	"github.com/hupao-creator/Chief/internal/core/plugin"
)

func (*Adapter) NativeHistoryIdentities(state json.RawMessage) []string {
	var binding struct {
		ID string `json:"sessionId"`
	}
	_ = json.Unmarshal(state, &binding)
	return []string{binding.ID}
}

func (a *Adapter) SampleNativeTasks(ctx context.Context, req plugin.NativeHistoryRequest) ([]plugin.NativeTask, error) {
	var tasks []plugin.NativeTask
	var partial error
	err := a.probe(ctx, req.Cwd, func(c *client, info initialization) error {
		if !info.Caps.Load {
			return errors.New("Antigravity does not expose ACP session history")
		}
		var page struct {
			Sessions []struct {
				SessionID, Cwd, ParentSessionID, AgentID string
			}
		}
		if err := c.call("session/list", object{}, &page); err != nil {
			return err
		}
		if page.Sessions == nil {
			return errors.New("Antigravity did not return an ACP session list")
		}
		sessions := 0
		for _, session := range page.Sessions[:min(len(page.Sessions), plugin.NativeHistoryCandidates)] {
			id := session.SessionID
			if id == "" || req.Owned(id) || session.ParentSessionID != "" || session.AgentID != "" || !filepath.IsAbs(session.Cwd) {
				continue
			}
			recent, err := c.historyTasks(id, session.Cwd)
			if c.canClose && err == nil {
				err = c.call("session/close", object{"sessionId": id}, nil)
			}
			if err != nil {
				partial = err
				continue
			}
			if len(recent) != 0 {
				tasks = append(tasks, recent...)
				sessions++
				if sessions == plugin.NativeHistorySessions {
					break
				}
			}
		}
		return partial
	})
	return tasks, err
}

func (c *client) historyTasks(id, cwd string) ([]plugin.NativeTask, error) {
	var recent []plugin.NativeTask
	var message strings.Builder
	inMessage := false
	messageID := ""
	flush := func() {
		if text := plugin.NativeTaskExcerpt(message.String()); text != "" {
			recent = append(recent, plugin.NativeTask{Text: text})
			if len(recent) > plugin.NativeHistoryTasksPerSession {
				recent = recent[1:]
			}
		}
		message.Reset()
		inMessage = false
		messageID = ""
	}
	rpc, err := c.send("session/load", object{"sessionId": id, "cwd": cwd, "mcpServers": []any{}}, func(f frame) error {
		if f.ID != nil {
			return c.unsupported(f)
		}
		if f.Method != "session/update" {
			return nil
		}
		var params struct {
			SessionID string
			Update    struct {
				SessionUpdate, ParentSessionID, AgentID, MessageID string
				Content                                            struct{ Type, Text string }
				Meta                                               struct{ Synthetic, IsMeta bool } `json:"_meta"`
			}
		}
		if json.Unmarshal(f.Params, &params) != nil || params.SessionID != id {
			return nil
		}
		update := params.Update
		if update.SessionUpdate != "user_message_chunk" {
			if inMessage {
				flush()
			}
			return nil
		}
		if update.ParentSessionID != "" || update.AgentID != "" || update.Meta.Synthetic || update.Meta.IsMeta {
			return nil
		}
		if inMessage && update.MessageID != "" && messageID != "" && update.MessageID != messageID {
			flush()
		}
		if update.Content.Type == "text" && message.Len() < 1400 {
			inMessage = true
			messageID = update.MessageID
			// Quote boundaries are reconstructed before dropping meta text.
			message.WriteString(update.Content.Text[:min(len(update.Content.Text), 1400-message.Len())])
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	if err := c.response(rpc, nil); err != nil {
		return nil, err
	}
	flush()
	return recent, nil
}
