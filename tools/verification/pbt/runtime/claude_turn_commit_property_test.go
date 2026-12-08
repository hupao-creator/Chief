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
		for _, existing := range []bool{true, false} {
			checkClaudeTurnCommit(t, rt, order, marker, existing)
		}
	})
}

func checkClaudeTurnCommit(t *testing.T, rt *rapid.T, order, marker string, existing bool) {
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
	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
	defer cancel()
	// An existing empty Thread has no native session. Seed the durable input
	// before opening Runtime so its first Send can be held at the same barrier.
	const threadID = "10000000-0000-4000-8000-000000000001"
	var wantIDs, wantInputs []string
	settings, err := json.Marshal(claude.Settings{
		ExecutablePath: "claude", Model: "fixture", PermissionMode: "auto", Effort: "medium",
		Thinking: &model.ThinkingChoice{Mode: "effort", Effort: "medium"}, GoalMode: !existing,
	})
	if err != nil {
		rt.Fatal(err)
	}
	record := model.ThreadRecord{SessionRecord: model.SessionRecord{
		ID: threadID, Cwd: root, HarnessID: "claude", Settings: settings,
		SessionState: json.RawMessage("null"), CreatedAt: 1, UpdatedAt: 1}, Title: "Fixture", Tags: []string{}}
	if _, err = db.Update(ctx, func(tx *store.Tx) error {
		if err := tx.Put("thread:"+threadID, record); err != nil {
			return err
		}
		return tx.SetOrder("threads", []string{threadID})
	}); err != nil {
		rt.Fatal(err)
	}
	r, err := core.New(context.Background(), core.Config{Store: db, DataDir: root, DefaultCwd: root,
		Harnesses: map[string]plugin.Harness{"claude": peer}})
	if err != nil {
		rt.Fatal(err)
	}
	defer r.Close(context.Background())
	if existing {
		first, err := r.SendThread(ctx, threadID, claudeInput("commit-first"))
		if err != nil {
			rt.Fatal(err)
		}
		waitClaudeCommitResult(rt, ctx, r, db, threadID, first.ExecutionID)
		wantIDs, wantInputs = []string{first.ExecutionID}, []string{"commit-first"}
	}
	sendCtx, cancelSend := context.WithCancel(ctx)
	defer cancelSend()
	type receipt struct {
		execution core.SendResult
		err       error
	}
	sent := make(chan receipt, 1)
	go func() {
		execution, err := r.SendThread(sendCtx, threadID, claudeInput(marker))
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
	if order == "commit" {
		if result.err != nil {
			rt.Fatal(result.err)
		}
		waitClaudeCommitResult(rt, ctx, r, db, threadID, result.execution.ExecutionID)
		wantIDs, wantInputs = append(wantIDs, result.execution.ExecutionID), append(wantInputs, marker)
	} else {
		if result.err == nil {
			rt.Fatal("cancelled first commit acknowledged input")
		}
		if order == "caller-cancel" {
			next, err := r.SendThread(ctx, threadID, claudeInput("commit-recovered"))
			if err != nil {
				rt.Fatal(err)
			}
			waitClaudeCommitResult(rt, ctx, r, db, threadID, next.ExecutionID)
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
	var restored model.ThreadRecord
	if found, err := reopened.Snapshot().Get("thread:"+threadID, &restored); err != nil || !found {
		rt.Fatalf("missing reopened Thread: %v", err)
	}
	state, err := claude.ParseState(restored.SessionState)
	if err != nil {
		rt.Fatal(err)
	}
	if (state.PrimarySessionID != "") != (len(wantIDs) != 0) || state.GoalPromptPending {
		rt.Fatalf("reopened session %q, pending goal %t, accepted turns %d", state.PrimarySessionID, state.GoalPromptPending, len(wantIDs))
	}
	if len(state.Turns) != len(wantIDs) {
		rt.Fatalf("reopened %d turns, expected %d", len(state.Turns), len(wantIDs))
	}
	for i, turn := range state.Turns {
		if slices.ContainsFunc(turn.Timeline, func(item map[string]any) bool {
			return item["content"] == "Before acknowledgement"
		}) {
			rt.Fatalf("reopened turn %d accepted output before its command started", i)
		}
		if !slices.ContainsFunc(turn.Timeline, func(item map[string]any) bool {
			return item["kind"] == "assistant" && item["content"] == "Lifecycle reply"
		}) {
			rt.Fatalf("reopened turn %d lost the assistant reply after command start", i)
		}
		if turn.ExecutionID != wantIDs[i] || turn.Status != "completed" || !slices.Equal(turn.Prompts, wantInputs[i:i+1]) {
			rt.Fatalf("reopened turn %d: id=%s status=%s prompts=%q", i, turn.ExecutionID, turn.Status, turn.Prompts)
		}
	}
	acceptedBeforeReopen := len(wantInputs)
	if order == "shutdown" {
		adapter := propertyClaude(rt, root, map[string]string{"PEER_COMPLETED_INPUTS": log})
		defer adapter.Close()
		resumed, err := core.New(context.Background(), core.Config{Store: reopened, DataDir: root, DefaultCwd: root,
			Harnesses: map[string]plugin.Harness{"claude": adapter}})
		if err != nil {
			rt.Fatal(err)
		}
		defer resumed.Close(context.Background())
		next, err := resumed.SendThread(ctx, threadID, claudeInput("commit-reopened"))
		if err != nil || next.ExecutionID == "" || slices.Contains(wantIDs, next.ExecutionID) {
			rt.Fatalf("first input after reopening: %+v, %v", next, err)
		}
		waitClaudeCommitResult(rt, ctx, resumed, reopened, threadID, next.ExecutionID)
		wantInputs = append(wantInputs, "commit-reopened")
	}
	var wantWire strings.Builder
	for i, input := range wantInputs {
		if existing && i == acceptedBeforeReopen {
			wantWire.WriteString("--resume\t")
		} else {
			wantWire.WriteString("--session-id\t")
		}
		if !existing && i == 0 {
			wantWire.WriteString("/goal ")
		}
		wantWire.WriteString(input + "\n")
	}
	writes, err := os.ReadFile(log)
	if err != nil || string(writes) != wantWire.String() {
		rt.Fatalf("native writes %q, expected %q: %v", writes, wantWire.String(), err)
	}
	t.Logf("Claude first commit %s, existing=%t: %d durable turns before reopen, %d native inputs", order, existing, acceptedBeforeReopen, len(wantInputs))
}

func waitClaudeCommitResult(rt *rapid.T, ctx context.Context, r *core.Runtime, db *store.Store, threadID, id string) {
	changes, unsubscribe := db.Subscribe()
	defer unsubscribe()
	for {
		rec, err := r.Thread(threadID)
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
