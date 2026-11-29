package runtime_test

import (
	"context"
	"encoding/json"
	"errors"
	"path/filepath"
	"reflect"
	"testing"

	"github.com/hupao-creator/Chief/internal/core/plugin"
	core "github.com/hupao-creator/Chief/internal/core/runtime"
	"github.com/hupao-creator/Chief/internal/core/store"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

type resetHarness struct {
	harness
	owner *resetHandle
}

func (p *resetHarness) Open(ctx context.Context, open plugin.OpenContext) (plugin.Handle, error) {
	p.owner = &resetHandle{handle: &handle{ctx: ctx, open: open}}
	return p.owner, nil
}

type resetHandle struct {
	*handle
	closeErr error
	closed   bool
}

func (h *resetHandle) Close() error {
	h.closed = true
	return h.closeErr
}

// Hold the Runtime in participant shutdown while the cancelled native lifetime
// publishes its final callback, before the host joins the handle via Close.
type resetParticipant struct{ stop func() error }

func (*resetParticipant) Start(context.Context, plugin.RuntimeStartContext) error { return nil }
func (p *resetParticipant) Stop(context.Context) error {
	if p.stop == nil {
		return nil
	}
	stop := p.stop
	p.stop = nil
	return stop()
}

func TestFactoryResetSettlementProperties(t *testing.T) {
	rapidcheck.Check(t, func(rt *rapid.T) {
		lateOutcome := rapid.SampledFrom([]string{"failed", "completed", "interrupted"}).Draw(rt, "late-outcome")
		delay := rapid.Int64Range(1, 1000).Draw(rt, "finish-offset-ms")
		failClose := rapid.Bool().Draw(rt, "native-close-failure")
		root := t.TempDir()
		db, err := store.Open(filepath.Join(root, "state.sqlite"))
		if err != nil {
			rt.Fatal(err)
		}
		defer db.Close()
		ctx := context.Background()
		peer, participant := &resetHarness{}, &resetParticipant{}
		r, err := core.New(ctx, core.Config{Store: db, DataDir: root, DefaultCwd: root, Contexts: participant,
			Harnesses: map[string]plugin.Harness{"fixture": peer}})
		if err != nil {
			rt.Fatal(err)
		}
		defer r.Close(ctx)
		task, err := create(r)
		if err != nil {
			rt.Fatal(err)
		}
		if e := task.Record.Observation.LatestExecution; e == nil || e.Terminal() {
			rt.Fatal("reset needs an active task")
		}
		owner := peer.owner
		cleanupErr := errors.New("native process did not exit")
		var canonical state
		participant.stop = func() error {
			if owner.ctx.Err() == nil || owner.closed {
				return errors.New("expected a cancelling native owner")
			}
			if err := owner.Interrupt(ctx); err != nil {
				return err
			}
			if err := json.Unmarshal(owner.open.SessionState.Read(), &canonical); err != nil {
				return err
			}
			first := canonical.Observation.LatestExecution
			late, err := (stateAdapter{}).Settle(plugin.SettleRequest{SessionState: raw(canonical),
				ExecutionID: first.ExecutionID, Outcome: lateOutcome, FinishedAt: *first.FinishedAt + delay})
			if err != nil {
				return err
			}
			owner.closeErr = owner.open.SessionState.Commit(ctx, late)
			if failClose {
				owner.closeErr = errors.Join(owner.closeErr, cleanupErr)
			}
			return nil
		}
		_, err = r.Invoke(ctx, "history:prepare-reset", nil)
		if !owner.closed {
			rt.Fatal("reset returned before closing the native owner")
		}
		if failClose && !errors.Is(err, cleanupErr) {
			rt.Fatalf("lost native close failure: %v", err)
		}
		wantPrepared := !failClose
		if (err == nil) != wantPrepared || r.FactoryResetPrepared() != wantPrepared {
			rt.Fatalf("reset prepared=%v, error=%v", r.FactoryResetPrepared(), err)
		}
		saved, err := r.Thread(task.Record.ID)
		if err != nil || !reflect.DeepEqual(saved.Observation, canonical.Observation) {
			rt.Fatalf("first settlement was lost: %+v, %v", saved.Observation, err)
		}
	})
}
