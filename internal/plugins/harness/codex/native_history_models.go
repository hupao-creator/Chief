package codex

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
)

// Only the recent end of the listed rollout is needed. Long conversations
// can be hundreds of MiB, and the first line in a tail may be incomplete.
func codexTurnModels(ctx context.Context, home, path, session string, archived bool) (map[string]plugin.NativeModelUse, error) {
	uses := map[string]plugin.NativeModelUse{}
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
	for {
		if err := ctx.Err(); err != nil {
			return uses, err
		}
		line, err := reader.ReadBytes('\n')
		if bytes.Contains(line, []byte(`"turn_context"`)) {
			var row struct {
				Type, Timestamp string
				Payload         struct {
					TurnID string `json:"turn_id"`
					Model  string
				}
			}
			if json.Unmarshal(line, &row) == nil && row.Type == "turn_context" && row.Payload.TurnID != "" {
				at, _ := time.Parse(time.RFC3339Nano, row.Timestamp)
				uses[row.Payload.TurnID] = plugin.NativeModelUse{Model: model.DispatchModel{Model: row.Payload.Model}, UsedAt: at}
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
