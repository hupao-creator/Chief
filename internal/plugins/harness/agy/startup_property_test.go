package agy

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/internal/platform/sqlite"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

func TestAntigravityStartupRecoveryProperties(test *testing.T) {
	rapidcheck.Check(test, func(t *rapid.T) {
		during := rapid.SampledFrom([]string{"running", "idle-with-background-work"}).Draw(t, "native-status")
		gap := rapid.SampledFrom([]string{"missing-row", "still-busy", "missing-column"}).Draw(t, "next-read")
		root := test.TempDir()
		peer, err := filepath.Abs("testdata/startup_peer.py")
		if err != nil {
			t.Fatal(err)
		}
		a := New(plugin.HostContext{
			ResolveExecutable: func(context.Context, string, string, string) (string, error) { return peer, nil },
			Environment: func(context.Context) (map[string]string, error) {
				return map[string]string{"HOME": root, "PATH": os.Getenv("PATH")}, nil
			},
		})
		ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
		defer cancel()
		h, err := a.Open(ctx, plugin.OpenContext{SessionState: &toolSnapshot{},
			ReadThread: func() model.SessionRecord { return model.SessionRecord{Cwd: root} }})
		if err != nil {
			t.Fatal(err)
		}
		defer h.Close()
		send := func(id string) {
			if err := h.Send(ctx, plugin.SendRequest{ExecutionID: id, Input: model.AgentInput{
				Parts: []model.AgentInputPart{{Kind: "text", Text: "fixture prompt"}}}}); err != nil {
				t.Fatal(err)
			}
		}
		send("first")
		dir := filepath.Join(root, ".gemini", "antigravity-cli")
		if err := os.MkdirAll(dir, 0700); err != nil {
			t.Fatal(err)
		}
		db, err := sqlite.Open(filepath.Join(dir, "conversation_summaries.db"), false)
		if err != nil {
			t.Fatal(err)
		}
		defer db.Close()
		exec := func(sql string) {
			if err := db.Exec(sql); err != nil {
				t.Fatal(err)
			}
		}
		exec("CREATE TABLE conversation_summaries (conversation_id TEXT, status TEXT, not_fully_idle INTEGER)")
		if during == "running" {
			exec("INSERT INTO conversation_summaries VALUES ('fixture', 'CASCADE_RUN_STATUS_RUNNING', 0)")
		} else {
			exec("INSERT INTO conversation_summaries VALUES ('fixture', 'CASCADE_RUN_STATUS_IDLE', 1)")
		}
		waitForIdle := func() {
			deadline, stop := context.WithTimeout(ctx, 80*time.Millisecond)
			defer stop()
			if _, err := a.Detect(deadline, root); !errors.Is(err, context.DeadlineExceeded) {
				t.Fatalf("probe for an unfinished session returned %v", err)
			}
		}
		waitForIdle()
		send("warm")
		switch gap {
		case "missing-row":
			exec("DELETE FROM conversation_summaries")
		case "missing-column":
			exec("ALTER TABLE conversation_summaries RENAME COLUMN not_fully_idle TO legacy_column")
		}
		waitForIdle()
		launches := func(want int) {
			raw, err := os.ReadFile(filepath.Join(root, "launches"))
			if err != nil || len(strings.Fields(string(raw))) != want {
				t.Fatalf("expected %d ACP launches, got %q: %v", want, raw, err)
			}
		}
		launches(1)
		if gap == "missing-column" {
			exec("ALTER TABLE conversation_summaries RENAME COLUMN legacy_column TO not_fully_idle")
		}
		exec("DELETE FROM conversation_summaries")
		exec("INSERT INTO conversation_summaries VALUES ('fixture', 'CASCADE_RUN_STATUS_IDLE', 0)")
		detect := func() {
			if found, err := a.Detect(ctx, root); err != nil || found.Status != "installed" {
				t.Fatalf("installation check: %+v, %v", found, err)
			}
		}
		detect()
		launches(2)
		// A peer that has never published a positive recovery flag can use a
		// legacy native index without the newer background-work column.
		send("next")
		exec("ALTER TABLE conversation_summaries DROP COLUMN not_fully_idle")
		detect()
		launches(3)
	})
}
