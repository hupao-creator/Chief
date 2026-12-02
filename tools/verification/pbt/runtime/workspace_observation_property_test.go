package runtime_test

import (
	"context"
	"os"
	"path/filepath"
	"sync"
	"testing"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/services/workspaces"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

type pausedPathCheck struct {
	context.Context
	entered chan struct{}
	proceed chan struct{}
	once    sync.Once
}

func (p *pausedPathCheck) Err() error {
	p.once.Do(func() { close(p.entered); <-p.proceed })
	return p.Context.Err()
}

func TestWorkspaceObservationProperties(test *testing.T) {
	rapidcheck.Check(test, func(t *rapid.T) {
		root, err := filepath.EvalSymlinks(test.TempDir())
		if err != nil {
			t.Fatal(err)
		}
		neighbor := filepath.Join(root, rapid.SampledFrom([]string{"Ledger ", "Review", "项目"}).Draw(t, "directory"))
		if err := os.Mkdir(neighbor, 0700); err != nil {
			t.Fatal(err)
		}
		manager := workspaces.New(workspaces.Paths{})
		other := workspaces.New(workspaces.Paths{})
		ctx := context.Background()
		row := model.ThreadRecord{SessionRecord: model.SessionRecord{ID: "ordinary", Cwd: neighbor}}
		token, err := manager.Observe(ctx, row, nil)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := other.Observe(ctx, row, token); err == nil {
			t.Fatal("foreign observation accepted")
		}
		other.ReleaseObservation(token)
		wrong := row
		wrong.ID = "another"
		if _, err := manager.Observe(ctx, wrong, token); err == nil {
			t.Fatal("wrong owner accepted")
		}
		wrong = row
		wrong.Cwd = root
		if _, err := manager.Observe(ctx, wrong, token); err == nil {
			t.Fatal("wrong directory accepted")
		}
		fresh, err := manager.Observe(ctx, row, token)
		if err != nil || fresh.Cwd != neighbor {
			t.Fatalf("ordinary observation: %v", err)
		}
		manager.ReleaseObservation(token)
		if _, err := manager.Observe(ctx, row, token); err == nil {
			t.Fatal("released observation accepted")
		}
		if err := manager.ClearOwned(ctx); err != nil {
			t.Fatal(err)
		}
		if _, err := manager.Observe(ctx, row, fresh); err == nil {
			t.Fatal("old generation accepted")
		}
		if _, err := manager.Observe(ctx, row, nil); err != nil {
			t.Fatal(err)
		}
		for _, action := range []string{"keep", "release", "reset"} {
			original, err := manager.Observe(ctx, row, nil)
			if err != nil {
				t.Fatal(err)
			}
			paused := &pausedPathCheck{Context: ctx, entered: make(chan struct{}), proceed: make(chan struct{})}
			result := make(chan error, 1)
			go func() { _, err := manager.Observe(paused, row, original); result <- err }()
			<-paused.entered
			if action == "release" {
				manager.ReleaseObservation(original)
			}
			if action == "reset" {
				err = manager.ClearOwned(ctx)
			}
			close(paused.proceed)
			observed := <-result
			if err != nil || (observed == nil) != (action == "keep") {
				t.Fatalf("revalidation during %s: %v, reset %v", action, observed, err)
			}
		}
	})
}
