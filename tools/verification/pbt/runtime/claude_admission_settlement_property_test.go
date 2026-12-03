package runtime_test

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	core "github.com/hupao-creator/Chief/internal/core/runtime"
	"github.com/hupao-creator/Chief/internal/core/store"
	"github.com/hupao-creator/Chief/internal/plugins/harness/claude"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

func TestClaudeAdmissionSettlementProperties(t *testing.T) {
	peer, err := filepath.Abs("testdata/claude_admission_peer.py")
	if err != nil {
		t.Fatal(err)
	}
	rapidcheck.Check(t, func(rt *rapid.T) {
		message := rapid.StringMatching("[a-z][a-z0-9 ]{0,32}").Draw(rt, "native-error")
		errorField := rapid.SampledFrom([]string{"errors", "result"}).Draw(rt, "native-error-field")
		root := t.TempDir()
		adapter := claude.New(plugin.HostContext{
			ResolveExecutable: func(context.Context, string, string, string) (string, error) { return peer, nil },
			Environment: func(context.Context) (map[string]string, error) {
				return map[string]string{
					"HOME": root, "PATH": os.Getenv("PATH"), "CLAUDE_CONFIG_DIR": filepath.Join(root, ".claude"),
					"PEER_ERROR": message, "PEER_ERROR_FIELD": errorField,
				}, nil
			},
			HarnessDataRoot: root, TemporaryWorkspaceRoot: root,
		})
		defer adapter.Close()
		db, err := store.Open(filepath.Join(root, "state.sqlite"))
		if err != nil {
			rt.Fatal(err)
		}
		defer db.Close()
		r, err := core.New(context.Background(), core.Config{Store: db, DataDir: root, DefaultCwd: root,
			Harnesses: map[string]plugin.Harness{"claude": adapter}})
		if err != nil {
			rt.Fatal(err)
		}
		defer r.Close(context.Background())
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		input := func(text string) model.AgentInput {
			return model.AgentInput{Parts: []model.AgentInputPart{{Kind: "text", Text: text}}}
		}
		settings := json.RawMessage(`{"executablePath":"claude","model":"fixture","permissionMode":"auto",
			"effort":"medium","thinking":{"mode":"effort","effort":"medium"}}`)
		task, err := r.CreateThread(ctx, core.CreateThreadRequest{HarnessID: "claude", Cwd: root,
			Settings: settings, Input: input("start")})
		if err != nil {
			rt.Fatal(err)
		}
		changes, unsubscribe := db.Subscribe()
		defer unsubscribe()
		sent := make(chan error, 1)
		go func() {
			_, err := r.SendThread(ctx, task.Record.ID, input("follow-up"))
			sent <- err
		}()
		// The peer withholds the follow-up's settings response until the first
		// native failure is visible through the production Store.
		for {
			select {
			case <-changes:
			case err := <-sent:
				rt.Fatalf("follow-up returned before the durable native failure: %v", err)
			case <-ctx.Done():
				rt.Fatal("timed out waiting for the native failure")
			}
			record, err := r.Thread(task.Record.ID)
			if err != nil {
				rt.Fatal(err)
			}
			end := record.Observation.LatestExecution
			if end != nil && end.Terminal() {
				if end.ExecutionID != task.Execution.ExecutionID || end.Status != "failed" || end.Error == nil || *end.Error != message {
					rt.Fatalf("lost original terminal result: %+v", end)
				}
				break
			}
		}
		if err := os.WriteFile(filepath.Join(root, "settled"), nil, 0600); err != nil {
			rt.Fatal(err)
		}
		select {
		case err := <-sent:
			if err == nil || !strings.Contains(err.Error(), "Claude execution ended before admission") ||
				strings.Contains(err.Error(), "terminal execution cannot change") {
				rt.Fatalf("follow-up after native failure: %v", err)
			}
		case <-ctx.Done():
			rt.Fatal("follow-up did not return after settlement")
		}
		next, err := r.SendThread(ctx, task.Record.ID, input("next"))
		if err != nil || next.ExecutionID == "" || next.ExecutionID == task.Execution.ExecutionID {
			rt.Fatalf("subsequent input could not start a new execution: %+v, %v", next, err)
		}
		continued, err := r.SendThread(ctx, task.Record.ID, input("accepted follow-up"))
		if err != nil || continued.ExecutionID != next.ExecutionID {
			rt.Fatalf("subsequent execution could not accept a follow-up: %+v, %v", continued, err)
		}
		record, err := r.Thread(task.Record.ID)
		if err != nil {
			rt.Fatal(err)
		}
		state, err := claude.ParseState(record.SessionState)
		if err != nil {
			rt.Fatal(err)
		}
		first := state.Find(task.Execution.ExecutionID)
		later := state.Find(next.ExecutionID)
		if first == nil || first.Status != "failed" || first.Error != message || !slices.Equal(first.Prompts, []string{"start"}) {
			rt.Fatal("the original failure or its accepted prompts changed")
		}
		if later == nil || !slices.Equal(later.Prompts, []string{"next", "accepted follow-up"}) {
			rt.Fatal("the subsequent execution did not retain its accepted prompts")
		}
	})
}
