package runtime

import (
	"context"
	"errors"
	"fmt"
	"path/filepath"
	"slices"
	"testing"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/internal/core/store"
	"github.com/hupao-creator/Chief/internal/services/directorytag"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

func TestTaskExecutionDirectoryProperties(test *testing.T) {
	rapidcheck.Check(test, func(t *rapid.T) {
		ctx := context.Background()
		db, err := store.Open(filepath.Join(test.TempDir(), "state.sqlite"))
		if err != nil {
			t.Fatal(err)
		}
		defer db.Close()
		r := &Runtime{config: Config{Store: db}}
		base := "/projects/Review "
		other := "/projects/Other"
		shared := "/checkouts/review "
		count := rapid.IntRange(2, 8).Draw(t, "shared-members")
		archived := true
		members := make([]model.ThreadRecord, count)
		for i := range members {
			cwd := base
			if i == count-1 {
				cwd = other
			}
			members[i] = model.ThreadRecord{SessionRecord: model.SessionRecord{ID: fmt.Sprintf("member-%d", i), Cwd: cwd, Worktree: &model.Worktree{Cwd: shared}}}
		}
		members[count-1].Archived = &archived
		row := func(id, cwd string) model.ThreadRecord {
			return model.ThreadRecord{SessionRecord: model.SessionRecord{ID: id, Cwd: cwd}}
		}
		plain := row("plain", base)
		retired := row("retired", other)
		retired.Worktree = &model.Worktree{RemovedCwd: "/removed"}
		chief, history := row("chief", "/chief"), row("history", "/history")
		chief.Moku, history.MokuHistory = true, true
		update := func(edit func(*store.Tx) error) {
			t.Helper()
			if _, err := db.Update(ctx, edit); err != nil {
				t.Fatal(err)
			}
		}
		update(func(tx *store.Tx) error {
			for _, thread := range append(slices.Clone(members), plain, retired, chief, history) {
				if err := tx.Put("thread:"+thread.ID, thread); err != nil {
					return err
				}
			}
			return tx.SetOrder("threads", []string{"history", members[0].ID, "plain"})
		})
		check := func(binding plugin.ScopeBinding, expected ...string) {
			t.Helper()
			capability := taskReadCapability{runtime: r, binding: binding}
			paths, err := capability.CaptureExecutionDirectories(ctx)
			slices.Sort(expected)
			if err != nil || !slices.Equal(paths, expected) {
				t.Fatalf("binding %+v: got %q (%v), want %q", binding, paths, err, expected)
			}
			// Cross-check scope, archival and worktree rules at the existing reader.
			list, err := capability.CaptureList(ctx, true)
			if err != nil {
				t.Fatal(err)
			}
			var fromList []string
			for _, task := range list {
				if task.ExecutionCwd != "" {
					fromList = append(fromList, task.ExecutionCwd)
				}
			}
			slices.Sort(fromList)
			if !slices.Equal(paths, slices.Compact(fromList)) {
				t.Fatalf("directory reader disagrees with ordinary task list: %q, %+v", paths, list)
			}
		}
		global := plugin.ScopeBinding{Kind: plugin.GlobalScope}
		bound := plugin.ScopeBinding{Kind: plugin.DirectoryScopeKind, Scope: directorytag.Scope(base)}
		check(global, shared, base)
		check(bound, shared, base)
		check(plugin.ScopeBinding{Kind: plugin.GlobalScope, Scope: "invalid"})
		// A typed write may be rolled back while a reader still holds the last
		// committed snapshot. The speculative execution path must not escape.
		abort := errors.New("rollback")
		_, err = db.Update(ctx, func(tx *store.Tx) error {
			moved := members[0]
			moved.Worktree = &model.Worktree{Cwd: "/speculative"}
			if err := tx.Put("thread:"+moved.ID, moved); err != nil {
				return err
			}
			r.tagThreads.remember(tx, &moved, moved.ID)
			return abort
		})
		if !errors.Is(err, abort) {
			t.Fatal(err)
		}
		for _, task := range members[:count-1] {
			update(func(tx *store.Tx) error { return tx.Delete("thread:" + task.ID) })
			check(global, shared, base)
		}
		check(bound, base)
		update(func(tx *store.Tx) error { return tx.Delete("thread:" + members[count-1].ID) })
		check(global, base)
		retired.Worktree = &model.Worktree{Cwd: shared}
		retired.Cwd = base
		update(func(tx *store.Tx) error {
			if err := tx.Put("thread:"+retired.ID, retired); err != nil {
				return err
			}
			r.tagThreads.remember(tx, &retired, retired.ID)
			return nil
		})
		check(bound, base, shared)
		check(global, base, shared)
	})
}
