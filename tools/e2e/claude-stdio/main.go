// Replay Claude startup failures and cumulative native usage through its real Handle.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	core "github.com/hupao-creator/Chief/internal/core/runtime"
	"github.com/hupao-creator/Chief/internal/core/store"
	"github.com/hupao-creator/Chief/internal/plugins/harness/claude"
)

func main() {
	root, err := os.MkdirTemp("", "chief-claude-stdio-")
	check(err)
	defer os.RemoveAll(root)
	peer, err := filepath.Abs("tools/e2e/claude-stdio/peer.py")
	check(err)
	var failures error
	for _, scenario := range []string{"refusal", "exit", "exit-before-read", "costs"} {
		if err := replay(root, peer, scenario); err != nil {
			failures = errors.Join(failures, fmt.Errorf("%s: %w", scenario, err))
		}
	}
	check(failures)
	fmt.Println("PASS Claude startup diagnostics and per-turn cost accounting")
}

func check(err error) {
	if err != nil {
		panic(err)
	}
}

func replay(root, peer, mode string) error {
	env := map[string]string{"HOME": root, "PATH": os.Getenv("PATH"), "PEER_MODE": mode}
	timeout := 15 * time.Second
	if mode == "refusal" {
		timeout = 4 * time.Second
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	if mode != "costs" {
		tr := claude.NewTransport(claude.TransportOptions{Executable: peer, Environment: env, Cwd: root, SessionID: "session", Resume: true})
		defer tr.Close()
		_, err := tr.Initialize(ctx)
		if err == nil {
			return errors.New("unexpected initialization success")
		}
		if mode == "refusal" && !strings.Contains(err.Error(), "provider rejected resumed session") ||
			strings.HasPrefix(mode, "exit") && !(strings.Contains(err.Error(), "exit status 23") && strings.Contains(err.Error(), "failed to load profile")) {
			return fmt.Errorf("missing native diagnosis: %w", err)
		}
		return nil
	}
	harness := claude.New(plugin.HostContext{
		ResolveExecutable: func(context.Context, string, string, string) (string, error) { return peer, nil },
		Environment:       func(context.Context) (map[string]string, error) { return env, nil },
		HarnessDataRoot:   root, TemporaryWorkspaceRoot: root,
	})
	defer harness.Close()
	db, err := store.Open(filepath.Join(root, "runtime.sqlite"))
	if err != nil {
		return err
	}
	defer db.Close()
	config := core.Config{Store: db, DataDir: root, DefaultCwd: root, Harnesses: map[string]plugin.Harness{"claude": harness}}
	r, err := core.New(ctx, config)
	if err != nil {
		return err
	}
	defer func() { r.Close(context.Background()) }()
	changes, unsubscribe := db.Subscribe()
	defer unsubscribe()
	var threadID, sessionID string
	for i, point := range []struct {
		native  string
		want    any
		restart string
	}{
		{`{"primary":2}`, 2., ""},
		{`{"primary":3,"helper":2}`, 3., ""},
		{`{"primary":3,"helper":2}`, 0., ""},
		{`{"primary":4}`, nil, ""},
		{`{"primary":1,"helper":3}`, nil, ""},
		{`{"primary":2,"helper":4}`, 2., ""},
		{`{"primary":6,"helper":2}`, 2., "baseline"},
		{`{"primary":15}`, nil, "missing"},
		{`{"primary":16}`, 1., ""},
		{`{"primary":9}`, 9., "downgrade"},
		{`{"primary":20}`, nil, "foreign"},
		{`{"primary":30,"delta":{"primary":3}}`, 3., "missing"},
		{`{"primary":30,"delta":{}}`, 0., ""},
	} {
		if point.restart != "" {
			if err := r.Close(ctx); err != nil {
				return err
			}
			realCwd, err := filepath.EvalSymlinks(root)
			if err != nil {
				return err
			}
			project := regexp.MustCompile(`[^a-zA-Z0-9]`).ReplaceAllString(realCwd, "-")
			dir := filepath.Join(root, ".claude", "projects", project)
			if err := os.MkdirAll(dir, 0700); err != nil {
				return err
			}
			transcript := filepath.Join(dir, sessionID+".jsonl")
			switch point.restart {
			case "foreign":
				env["PEER_VERSION"] = "2.1.300"
				if err := os.WriteFile(transcript, []byte(`{"type":"cost-state","sessionId":"foreign","modelUsage":{"primary":{"costUSD":1}}}`), 0600); err != nil {
					return err
				}
			case "missing":
				if err := os.Remove(transcript); err != nil {
					return err
				}
			default:
				// The last complete cost-state precedes unrelated and truncated rows.
				content := fmt.Sprintf(`{"type":"cost-state","sessionId":%q,"modelUsage":{"primary":{"costUSD":5},"helper":{"costUSD":1}}}
{"type":"cost-state","sessionId":"foreign","modelUsage":{"primary":{"costUSD":55}}}
{`, sessionID)
				if err := os.WriteFile(transcript, []byte(content), 0600); err != nil {
					return err
				}
				if point.restart == "downgrade" {
					env["PEER_VERSION"] = "2.1.276"
				}
			}
			r, err = core.New(ctx, config)
			if err != nil {
				return err
			}
		}
		input := model.AgentInput{Parts: []model.AgentInputPart{{Kind: "text", Text: point.native}}}
		if i == 0 {
			task, createErr := r.CreateThread(ctx, core.CreateThreadRequest{HarnessID: "claude", Cwd: root, Settings: json.RawMessage(`{"executablePath":"claude","model":"fixture","thinking":{"mode":"fixed"},"permissionMode":"auto"}`), Input: input})
			err = createErr
			threadID = task.Record.ID
		} else {
			_, err = r.SendThread(ctx, threadID, input)
		}
		if err != nil {
			return err
		}
		for {
			record, err := r.Thread(threadID)
			if err != nil {
				return err
			}
			state, err := claude.ParseState(record.SessionState)
			if err != nil {
				return err
			}
			if len(state.Turns) == i+1 && state.Current().Status == "completed" {
				sessionID = state.PrimarySessionID
				if got := state.Current().Usage["costUsd"]; got != point.want {
					return fmt.Errorf("turn %d cost = %v, want %v", i+1, got, point.want)
				}
				break
			}
			select {
			case <-changes:
			case <-ctx.Done():
				return ctx.Err()
			}
		}
	}
	return nil
}
