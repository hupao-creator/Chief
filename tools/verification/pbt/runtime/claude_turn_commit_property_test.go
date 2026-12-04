package runtime_test

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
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

type gatedClaude struct {
	*claude.Harness
	marker           string
	once             sync.Once
	entered, release chan struct{}
}

func (g *gatedClaude) Open(ctx context.Context, open plugin.OpenContext) (plugin.Handle, error) {
	open.SessionState = gatedClaudeStore{open.SessionState, g}
	return g.Harness.Open(ctx, open)
}

type gatedClaudeStore struct {
	plugin.SessionStore
	gate *gatedClaude
}

func (s gatedClaudeStore) Commit(ctx context.Context, raw json.RawMessage) error {
	state, err := claude.ParseState(raw)
	if err != nil {
		return err
	}
	if turn := state.Current(); turn != nil && turn.Status == "running" && slices.Equal(turn.Prompts, []string{s.gate.marker}) {
		s.gate.once.Do(func() {
			close(s.gate.entered)
			select {
			case <-s.gate.release:
			case <-ctx.Done():
			}
		})
	}
	return s.SessionStore.Commit(ctx, raw)
}

func TestClaudeTurnCommitProperties(t *testing.T) {
	rapidcheck.Check(t, func(rt *rapid.T) {
		order := rapid.SampledFrom([]string{"shutdown", "caller-cancel", "commit"}).Draw(rt, "first-commit")
		marker := "commit-candidate-" + rapid.StringMatching("[a-z]{1,16}").Draw(rt, "prompt")
		root := t.TempDir()
		log := filepath.Join(root, "native-inputs")
		peer := &gatedClaude{Harness: propertyClaude(rt, root, map[string]string{"PEER_COMPLETED_INPUTS": log}),
			marker: marker, entered: make(chan struct{}), release: make(chan struct{})}
		defer peer.Close()
		path := filepath.Join(root, "state.sqlite")
		db, err := store.Open(path)
		if err != nil {
			rt.Fatal(err)
		}
		defer db.Close()
		r, err := core.New(context.Background(), core.Config{Store: db, DataDir: root, DefaultCwd: root,
			Harnesses: map[string]plugin.Harness{"claude": peer}})
		if err != nil {
			rt.Fatal(err)
		}
		defer r.Close(context.Background())
		ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
		defer cancel()
		changes, unsubscribe := db.Subscribe()
		defer unsubscribe()
		task, err := r.CreateThread(ctx, core.CreateThreadRequest{HarnessID: "claude", Cwd: root,
			Settings: json.RawMessage(claudeFixtureThreadSettings), Input: claudeInput("commit-first")})
		if err != nil {
			rt.Fatal(err)
		}
		waitCompleted := func(id string) {
			for {
				rec, err := r.Thread(task.Record.ID)
				if err != nil {
					rt.Fatal(err)
				}
				if e := rec.Observation.LatestExecution; e != nil && e.ExecutionID == id && e.Status == "completed" {
					return
				}
				select {
				case <-changes:
				case <-ctx.Done():
					rt.Fatalf("execution %s did not finish: %v", id, ctx.Err())
				}
			}
		}
		waitCompleted(task.Execution.ExecutionID)
		sendCtx, cancelSend := context.WithCancel(ctx)
		defer cancelSend()
		type receipt struct {
			execution core.SendResult
			err       error
		}
		sent := make(chan receipt, 1)
		go func() {
			execution, err := r.SendThread(sendCtx, task.Record.ID, claudeInput(marker))
			sent <- receipt{execution, err}
		}()
		select {
		case <-peer.entered:
		case <-ctx.Done():
			rt.Fatal("first Claude snapshot did not reach the store barrier")
		}
		switch order {
		case "commit":
			close(peer.release)
		case "caller-cancel":
			cancelSend()
		case "shutdown":
			if err := r.Close(ctx); err != nil {
				rt.Fatalf("shutdown at unpublished turn: %v", err)
			}
		}
		var result receipt
		select {
		case result = <-sent:
		case <-ctx.Done():
			rt.Fatal("input did not settle")
		}
		wantIDs, wantInputs := []string{task.Execution.ExecutionID}, []string{"commit-first"}
		if order == "commit" {
			if result.err != nil {
				rt.Fatal(result.err)
			}
			waitCompleted(result.execution.ExecutionID)
			wantIDs, wantInputs = append(wantIDs, result.execution.ExecutionID), append(wantInputs, marker)
		} else {
			if result.err == nil {
				rt.Fatal("cancelled first commit acknowledged input")
			}
			if order == "caller-cancel" {
				next, err := r.SendThread(ctx, task.Record.ID, claudeInput("commit-recovered"))
				if err != nil {
					rt.Fatal(err)
				}
				waitCompleted(next.ExecutionID)
				wantIDs, wantInputs = append(wantIDs, next.ExecutionID), append(wantInputs, "commit-recovered")
			}
		}
		if err := r.Close(ctx); err != nil {
			rt.Fatal(err)
		}
		if err := db.Close(); err != nil {
			rt.Fatal(err)
		}
		reopened, err := store.Open(path)
		if err != nil {
			rt.Fatal(err)
		}
		defer reopened.Close()
		var record model.ThreadRecord
		if found, err := reopened.Snapshot().Get("thread:"+task.Record.ID, &record); err != nil || !found {
			rt.Fatalf("missing reopened Thread: %v", err)
		}
		state, err := claude.ParseState(record.SessionState)
		if err != nil {
			rt.Fatal(err)
		}
		if len(state.Turns) != len(wantIDs) {
			rt.Fatalf("reopened %d turns, expected %d", len(state.Turns), len(wantIDs))
		}
		for i, turn := range state.Turns {
			if turn.ExecutionID != wantIDs[i] || turn.Status != "completed" || !slices.Equal(turn.Prompts, wantInputs[i:i+1]) {
				rt.Fatalf("reopened turn %d: id=%s status=%s prompts=%q", i, turn.ExecutionID, turn.Status, turn.Prompts)
			}
		}
		writes, err := os.ReadFile(log)
		if err != nil || !slices.Equal(strings.Fields(string(writes)), wantInputs) {
			rt.Fatalf("native writes %q, expected %q: %v", writes, wantInputs, err)
		}
		t.Logf("Claude first commit %s: %d durable turns and native inputs", order, len(wantIDs))
	})
}
