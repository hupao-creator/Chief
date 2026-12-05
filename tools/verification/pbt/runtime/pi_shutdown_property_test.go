package runtime_test

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/internal/plugins/harness/pi"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

func TestPiShutdownCheckpointProperties(test *testing.T) {
	peer, err := filepath.Abs("testdata/pi_shutdown_peer.py")
	if err != nil {
		test.Fatal(err)
	}
	rapidcheck.Check(test, func(t *rapid.T) {
		// Use one spelling for the cwd in Go and in the peer's absolute replies
		// (macOS exposes the temporary volume through /var and /private/var).
		root, err := filepath.EvalSymlinks(test.TempDir())
		if err != nil {
			t.Fatal(err)
		}
		path := rapid.SampledFrom([]string{"initial.jsonl", "switched.jsonl"}).Draw(t, "session after prompt")
		write := rapid.Bool().Draw(t, "write on EOF")
		final := fmt.Sprintf("{\"type\":\"session\",\"version\":3,\"id\":\"final-%d\"}\n", rapid.IntRange(1, 99999).Draw(t, "session number"))
		plan, err := json.Marshal(map[string]any{"path": path, "absolute": rapid.Bool().Draw(t, "absolute session path"), "write": write, "jsonl": final})
		if err != nil {
			t.Fatal(err)
		}
		if err = os.WriteFile(filepath.Join(root, "plan.json"), plan, 0600); err != nil {
			t.Fatal(err)
		}
		const initial = "{\"type\":\"session\",\"version\":3,\"id\":\"initial\"}\n"
		if err = os.WriteFile(filepath.Join(root, "initial.jsonl"), []byte(initial), 0600); err != nil {
			t.Fatal(err)
		}
		ctx, cancel := context.WithTimeout(test.Context(), 10*time.Second)
		defer cancel()
		adapter := pi.New(plugin.HostContext{
			HarnessDataRoot:   root,
			ResolveExecutable: func(context.Context, string, string, string) (string, error) { return peer, nil },
			Environment: func(context.Context) (map[string]string, error) {
				return map[string]string{"HOME": root, "PATH": os.Getenv("PATH")}, nil
			},
		})
		defer adapter.Close()
		store := &sessionSnapshot{}
		open := plugin.OpenContext{ThreadID: "thread", SessionState: store, ReadThread: func() model.SessionRecord {
			return model.SessionRecord{Cwd: root, Settings: json.RawMessage(`{"provider":"fixture","model":"fixture","thinkingLevel":"off"}`)}
		}}
		life, shutdown := context.WithCancel(ctx)
		defer shutdown()
		handle, err := adapter.Open(life, open)
		if err != nil {
			t.Fatal(err)
		}
		defer handle.Close()
		err = handle.Send(ctx, plugin.SendRequest{ExecutionID: "exec", Input: model.AgentInput{Parts: []model.AgentInputPart{{Kind: "text", Text: "hello"}}}})
		if err != nil {
			t.Fatal(err)
		}
		switch rapid.SampledFrom([]string{"stop", "close", "shutdown"}).Draw(t, "stop source") {
		case "stop":
			err = handle.Interrupt(ctx)
		case "close":
			err = handle.Close()
		case "shutdown":
			shutdown()
			err = handle.Close()
		}
		if err != nil {
			t.Fatal(err)
		}
		var saved pi.State
		if err = json.Unmarshal(store.Read(), &saved); err != nil {
			t.Fatal(err)
		}
		want := ""
		if write {
			want = final
		} else if path == "initial.jsonl" {
			want = initial
		}
		expectedPath := filepath.Join(root, path)
		disk, readErr := os.ReadFile(expectedPath)
		if want == "" {
			if !os.IsNotExist(readErr) {
				t.Fatalf("expected absent session file %q, got %q, err %v", expectedPath, disk, readErr)
			}
		} else if readErr != nil || string(disk) != want {
			t.Fatalf("peer file after shutdown %q, err %v, want %q", disk, readErr, want)
		}
		if saved.SessionFile != expectedPath || saved.NativeSessionJSONL != want {
			t.Fatalf("checkpoint path=%q contents=%q, want %q %q", saved.SessionFile, saved.NativeSessionJSONL, expectedPath, want)
		}
		if len(saved.Executions) != 1 || saved.Executions[0].ExecutionID != "exec" || saved.Executions[0].Status != "interrupted" {
			t.Fatalf("executions after shutdown: %+v", saved.Executions)
		}
	})
}
