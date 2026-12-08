package agy

import (
	"context"
	"encoding/json"
	"errors"
	"path/filepath"
	"strings"
	"time"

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
		params := object{}
		for {
			var page struct {
				NextCursor string
				Sessions   []struct {
					SessionID, Cwd, ParentSessionID, AgentID string
					UpdatedAt                                time.Time
				}
			}
			if err := c.call("session/list", params, &page); err != nil {
				return err
			}
			if page.Sessions == nil {
				return errors.New("Antigravity did not return an ACP session list")
			}
			for _, session := range page.Sessions {
				id := session.SessionID
				if id == "" || req.Owned(id) || session.ParentSessionID != "" || session.AgentID != "" || !filepath.IsAbs(session.Cwd) || req.Window.Earlier(session.UpdatedAt) {
					continue
				}
				recent, err := c.historyTasks(id, session.Cwd, req.Window)
				if c.canClose && err == nil {
					err = c.call("session/close", object{"sessionId": id}, nil)
				}
				if err != nil {
					partial = err
					continue
				}
				tasks = append(tasks, recent...)
				if len(tasks) >= plugin.NativeHistorySampleSize {
					return partial
				}
			}
			if page.NextCursor == "" || page.NextCursor == params["cursor"] {
				break
			}
			params["cursor"] = page.NextCursor
		}
		return partial
	})
	return tasks, err
}

func (c *client) historyTasks(id, cwd string, window *plugin.NativeHistoryWindow) ([]plugin.NativeTask, error) {
	var recent []plugin.NativeTask
	var message strings.Builder
	var sent time.Time
	inMessage := false
	messageID := ""
	flush := func() {
		if text := plugin.NativeTaskExcerpt(message.String()); text != "" && window.Includes(sent) {
			recent = append(recent, plugin.NativeTask{Text: text, SentAt: sent})
			if len(recent) > plugin.NativeHistorySampleSize {
				recent = recent[1:]
			}
		}
		message.Reset()
		sent = time.Time{}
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
				Timestamp                                          time.Time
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
			if !inMessage {
				sent = update.Timestamp
			}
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
