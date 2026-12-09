package codex

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/hupao-creator/Chief/internal/core/plugin"
)

type historyTurn struct {
	use       plugin.NativeModelUse
	userTimes map[string][]time.Time
}

// Only the recent end of the listed rollout is needed. Long conversations
// can be hundreds of MiB, and the first line in a tail may be incomplete.
func codexTurnHistory(ctx context.Context, home, path, session string, archived bool) (map[string]*historyTurn, error) {
	uses := map[string]*historyTurn{}
	if !filepath.IsAbs(path) || !strings.HasSuffix(filepath.Base(path), "-"+session+".jsonl") {
		return uses, nil
	}
	dir := "sessions"
	if archived {
		dir = "archived_sessions"
	}
	root, err := filepath.EvalSymlinks(filepath.Join(home, dir))
	if err != nil {
		return uses, err
	}
	path, err = filepath.EvalSymlinks(path)
	if err != nil {
		return uses, err
	}
	rel, err := filepath.Rel(root, path)
	if err != nil || !filepath.IsLocal(rel) {
		return uses, nil
	}
	f, err := os.OpenInRoot(root, rel)
	if err != nil {
		return uses, err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil || !info.Mode().IsRegular() {
		return uses, err
	}
	const limit = 8 << 20
	start := max(0, info.Size()-limit)
	reader := bufio.NewReader(io.NewSectionReader(f, start, info.Size()-start))
	if start > 0 {
		_, _ = reader.ReadBytes('\n')
	}
	var current *historyTurn
	for {
		if err := ctx.Err(); err != nil {
			return uses, err
		}
		line, err := reader.ReadBytes('\n')
		var row struct {
			Type      string
			Timestamp time.Time
			Payload   struct {
				Type, Model, Effort, Role string
				TurnID                    string `json:"turn_id"`
				ServiceTier               string `json:"service_tier"`
				Content                   json.RawMessage
			}
		}
		if json.Unmarshal(line, &row) == nil {
			p := row.Payload
			if p.TurnID != "" && (row.Type == "turn_context" || (row.Type == "event_msg" && p.Type == "task_started")) {
				current = uses[p.TurnID]
				if current == nil {
					current = &historyTurn{userTimes: map[string][]time.Time{}}
					uses[p.TurnID] = current
				}
				if row.Type == "turn_context" {
					current.use = plugin.NativeModelUse{Configuration: plugin.NativeTaskConfiguration{
						Model: p.Model, Effort: p.Effort, ServiceTier: p.ServiceTier}, UsedAt: row.Timestamp}
				}
			}
			if current != nil && row.Type == "response_item" && p.Type == "message" && p.Role == "user" {
				var parts []struct{ Type, Text string }
				if json.Unmarshal(p.Content, &parts) == nil {
					var texts []string
					for _, part := range parts {
						if part.Type == "input_text" {
							texts = append(texts, part.Text)
						}
					}
					key := strings.Join(texts, "\x00")
					current.userTimes[key] = append(current.userTimes[key], row.Timestamp)
				}
			}
		}
		if errors.Is(err, io.EOF) {
			return uses, nil
		}
		if err != nil {
			return uses, err
		}
	}
}
