package runtime_test

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/internal/plugins/harness/claude"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

// This store can lose the reply to a successful commit. The production Runtime
// properties separately exercise the actual SQLite admission and reopen path.
type sessionSnapshot struct {
	mu        sync.Mutex
	raw       json.RawMessage
	loseReply bool
	changed   chan struct{}
}

func (s *sessionSnapshot) Read() json.RawMessage {
	s.mu.Lock()
	defer s.mu.Unlock()
	return slices.Clone(s.raw)
}

func (s *sessionSnapshot) Commit(ctx context.Context, raw json.RawMessage) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := ctx.Err(); err != nil {
		return err
	}
	s.raw = slices.Clone(raw)
	select {
	case s.changed <- struct{}{}:
	default:
	}
	if s.loseReply {
		s.loseReply = false
		return errors.New("fixture lost commit acknowledgement")
	}
	return nil
}

func TestClaudeSessionRecoveryProperties(t *testing.T) {
	rapidcheck.Check(t, func(rt *rapid.T) {
		scenario := rapid.SampledFrom([]string{"startup", "refusal", "fallback", "ordinary-error", "commit-unknown", "wire-lost", "confirmed-exit", "no-fallback"}).Draw(rt, "first-outcome")
		notice := "none"
		if scenario == "ordinary-error" {
			notice = rapid.SampledFrom([]string{"none", "foreign-session", "foreign-input", "before-echo"}).Draw(rt, "refusal-notice")
		}
		refused := scenario == "refusal" || scenario == "no-fallback"
		origin := rapid.SampledFrom([]string{"empty", "legacy", "legacy-startup", "fork"}).Draw(rt, "source")
		reopen := rapid.Bool().Draw(rt, "reopen")
		root := t.TempDir()
		peer, err := filepath.Abs("testdata/claude_session_peer.py")
		if err != nil {
			rt.Fatal(err)
		}
		adapter := claude.New(plugin.HostContext{
			ResolveExecutable: func(context.Context, string, string, string) (string, error) { return peer, nil },
			Environment: func(context.Context) (map[string]string, error) {
				return map[string]string{
					"HOME": root, "PATH": os.Getenv("PATH"), "PEER_SESSION_SCENARIO": scenario, "PEER_REFUSAL_NOTICE": notice}, nil
			},
		})
		defer adapter.Close()
		state := claude.NewState()
		if strings.HasPrefix(origin, "legacy") {
			state.PrimarySessionID = "saved"
			turn := state.NewTurn("historical", claudeInput("original"), claude.Settings{})
			turn.Status = "completed"
			if origin == "legacy-startup" {
				turn.Status = "failed"
				turn.Error = "fixture first launch failed"
				turn.Timeline = append(turn.Timeline, map[string]any{"kind": "error", "id": "legacy-error", "createdAt": turn.UpdatedAt})
			} else {
				turn.Timeline[0]["checkpointId"] = "old-checkpoint"
			}
			turn.FinishedAt = &turn.UpdatedAt
		} else if origin == "fork" {
			state.PendingFork = map[string]any{"sourceSessionId": "parent", "checkpointId": "checkpoint"}
			state.ForkHistory = map[string]any{"sourceSessionId": "parent", "items": []any{}}
		}
		raw, err := state.Encode()
		if err != nil {
			rt.Fatal(err)
		}
		store := &sessionSnapshot{raw: raw, changed: make(chan struct{}, 1)}
		ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
		defer cancel()
		record := model.SessionRecord{ID: "thread", Cwd: root, HarnessID: "claude", Settings: json.RawMessage(claudeFixtureThreadSettings)}
		open := func() plugin.Handle {
			handle, err := adapter.Open(ctx, plugin.OpenContext{ThreadID: "thread", ReadThread: func() model.SessionRecord { return record }, SessionState: store})
			if err != nil {
				rt.Fatal(err)
			}
			return handle
		}
		handle := open()
		defer func() {
			if err := handle.Close(); err != nil {
				rt.Error(err)
			}
		}()
		send := func(id string) error {
			return handle.Send(ctx, plugin.SendRequest{ExecutionID: id, Input: claudeInput(id)})
		}
		settled := func(id string) *claude.State {
			for {
				s, err := claude.ParseState(store.Read())
				if err != nil {
					rt.Fatal(err)
				}
				if turn := s.Find(id); turn != nil && turn.Status != "running" {
					return s
				}
				select {
				case <-store.changed:
				case <-ctx.Done():
					rt.Fatal(ctx.Err())
				}
			}
		}
		beforeInput := scenario == "startup" || scenario == "commit-unknown"
		store.loseReply = scenario == "commit-unknown"
		if err := send("first"); (err != nil) != beforeInput {
			rt.Fatalf("first send: %v", err)
		}
		first := settled("first")
		unconfirmed := beforeInput || scenario == "wire-lost"
		if unconfirmed {
			expected := ""
			if origin == "legacy" {
				expected = "saved"
			}
			if first.PrimarySessionID != expected || (first.PendingFork != nil) != (origin == "fork") {
				rt.Fatalf("pre-input binding: %s, %v", first.PrimarySessionID, first.PendingFork)
			}
		} else if first.PrimarySessionID == "" || first.PendingFork != nil || first.PrimarySessionRefused != (refused) {
			rt.Fatal("wrong binding after result")
		}
		turn := first.Find("first")
		if (turn.Status == "completed") != (scenario == "fallback") || (refused || scenario == "ordinary-error") && turn.Error != "fixture provider refusal" {
			rt.Fatalf("first outcome: %s %q", turn.Status, turn.Error)
		}
		prior, _ := json.Marshal(turn)
		if reopen {
			if err := handle.Close(); err != nil {
				rt.Fatal(err)
			}
			handle = open()
		}
		if err := send("second"); err != nil {
			rt.Fatal(err)
		}
		next := settled("second")
		after, _ := json.Marshal(next.Find("first"))
		if next.Current().Status != "completed" || next.PrimarySessionID == "" || next.PrimarySessionRefused || !bytes.Equal(prior, after) {
			rt.Fatal("new input or historical outcome changed")
		}
		if !unconfirmed && (first.PrimarySessionID != next.PrimarySessionID) != (refused) {
			rt.Fatal("wrong session for independent input")
		}
		lines := func(name string) [][]string {
			data, err := os.ReadFile(filepath.Join(root, name))
			if err != nil {
				rt.Fatal(err)
			}
			var rows [][]string
			for _, line := range bytes.Split(bytes.TrimSpace(data), []byte("\n")) {
				var row []string
				if err := json.Unmarshal(line, &row); err != nil {
					rt.Fatal(err)
				}
				rows = append(rows, row)
			}
			return rows
		}
		writes := lines("inputs")
		wantWrites := [][]string{{next.PrimarySessionID, "second"}}
		if !beforeInput {
			wantWrites = append([][]string{{turn.NativeSessionID, "first"}}, wantWrites...)
		}
		if !slices.EqualFunc(writes, wantWrites, slices.Equal[[]string]) {
			rt.Fatalf("native writes: %v", writes)
		}
		launches := lines("launches")
		wantLaunches := 1
		if scenario == "startup" || refused || scenario == "confirmed-exit" || scenario == "wire-lost" || reopen && !beforeInput {
			wantLaunches++
		}
		if len(launches) != wantLaunches {
			rt.Fatalf("launches: %v", launches)
		}
		for i, flags := range launches {
			switch {
			case i > 0 && refused:
				if !slices.Equal(flags, []string{"--session-id=" + next.PrimarySessionID}) {
					rt.Fatal(flags)
				}
			case i > 0 && !unconfirmed:
				if !slices.Equal(flags, []string{"--resume=" + first.PrimarySessionID}) {
					rt.Fatal(flags)
				}
			case origin == "legacy":
				if !slices.Equal(flags, []string{"--resume=saved"}) {
					rt.Fatal(flags)
				}
			case origin == "fork":
				if len(flags) != 4 || flags[0] != "--resume=parent" || flags[1] != "--fork-session" || !strings.HasPrefix(flags[2], "--session-id=") || flags[3] != "--resume-session-at=checkpoint" {
					rt.Fatal(flags)
				}
			default:
				if len(flags) != 1 || !strings.HasPrefix(flags[0], "--session-id=") {
					rt.Fatal(flags)
				}
			}
		}
		if scenario == "fallback" {
			if _, err := handle.Read(ctx, "read-only-question"); err == nil || err.Error() != "fixture read refusal" {
				rt.Fatalf("read refusal: %v", err)
			}
			if len(lines("inputs")) != len(wantWrites)+1 {
				rt.Fatal("read refusal was retried")
			}
		}
		if refused {
			checkpoint := turn.Timeline[0]["checkpointId"]
			for selector, owner := range map[string]string{fmt.Sprint(checkpoint): first.PrimarySessionID, "old-checkpoint": "saved"} {
				if selector == "old-checkpoint" && origin != "legacy" {
					continue
				}
				record.SessionState = store.Read()
				req, _ := json.Marshal(map[string]string{"checkpointId": selector})
				fork, err := adapter.Fork(ctx, plugin.ForkRequest{Source: model.ThreadRecord{SessionRecord: record}, Request: req})
				if err != nil {
					rt.Fatal(err)
				}
				branch, err := claude.ParseState(fork.SessionState)
				if err != nil || branch.PendingFork["sourceSessionId"] != owner {
					rt.Fatalf("historical fork: %v %v", branch, err)
				}
			}
			record.SessionState = store.Read()
			fork, err := adapter.Fork(ctx, plugin.ForkRequest{Source: model.ThreadRecord{SessionRecord: record}, Request: json.RawMessage(`{"executionId":"first"}`)})
			if err != nil {
				rt.Fatal(err)
			}
			branch, err := claude.ParseState(fork.SessionState)
			if err != nil || branch.PendingFork["sourceSessionId"] != first.PrimarySessionID || branch.PendingFork["checkpointId"] != "native-checkpoint" {
				rt.Fatalf("exact fork: %v %v", branch, err)
			}
		}
	})
}
