package runtime_test

import (
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"testing"
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	core "github.com/hupao-creator/Chief/internal/core/runtime"
	"github.com/hupao-creator/Chief/internal/core/store"
	"github.com/hupao-creator/Chief/internal/hosts/applicationhost"
	"github.com/hupao-creator/Chief/internal/platform/applicationprocess"
	"github.com/hupao-creator/Chief/internal/platform/environment"
	gitapp "github.com/hupao-creator/Chief/internal/plugins/applications/git"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

// Observe the monitor's completed transaction before stopping its participant.
// Restarting it admits the next real poll without a five-second timer dependency.
type observedGit struct {
	*gitapp.Service
	domain plugin.DomainClient
	done   chan error
}

func (s *observedGit) Register(r plugin.Registry) error {
	return s.Service.Register(observedGitRegistration{r, s})
}

type observedGitRegistration struct {
	plugin.Registry
	service *observedGit
}

func (r observedGitRegistration) BackgroundAgent(def plugin.BackgroundAgentDefinition) error {
	create := def.Create
	def.Create = func(ctx plugin.BackgroundAgentContext) (plugin.RuntimeParticipant, error) {
		r.service.domain = ctx.Domain
		ctx.Domain = observedGitCommand{ctx.Domain, r.service.done}
		return create(ctx)
	}
	return r.Registry.BackgroundAgent(def)
}

type observedGitCommand struct {
	plugin.DomainClient
	done chan<- error
}

func (c observedGitCommand) Execute(ctx context.Context, id string, input json.RawMessage, options plugin.DomainCommandOptions) (json.RawMessage, error) {
	result, err := c.DomainClient.Execute(ctx, id, input, options)
	select {
	case c.done <- err:
		// Keep the completed monitor out of the next generated observation.
		<-ctx.Done()
	case <-ctx.Done():
	}
	return result, err
}

func TestGitMonitorReceiptProperties(test *testing.T) {
	rapidcheck.Check(test, func(t *rapid.T) {
		check := func(err error) {
			t.Helper()
			if err != nil {
				t.Fatal(err)
			}
		}
		ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
		defer cancel()
		root, worktree := test.TempDir(), test.TempDir()
		// Isolate user Git configuration and hooks, including the init template.
		env := map[string]string{"PATH": os.Getenv("PATH"), "HOME": root, "GIT_CONFIG_NOSYSTEM": "1", "GIT_TEMPLATE_DIR": ""}
		init := exec.CommandContext(ctx, "git", "init", "-q", worktree)
		init.Env = environment.Slice(env)
		check(init.Run())
		db, err := store.Open(filepath.Join(root, "state.sqlite"))
		check(err)
		defer db.Close()
		resolver := environment.New(env)
		defer resolver.Close()
		processes := applicationprocess.New(ctx, resolver)
		defer processes.Close(context.Background())
		r, err := core.New(ctx, core.Config{DataDir: root, DefaultCwd: root, Store: db, ProcessFactory: processes.ForCwd})
		check(err)
		defer r.Close(context.Background())
		_, err = db.Update(ctx, func(tx *store.Tx) error {
			return tx.Put("thread:example", model.ThreadRecord{SessionRecord: model.SessionRecord{ID: "example", Cwd: worktree}})
		})
		check(err)
		git := &observedGit{Service: gitapp.New(), done: make(chan error, 1)}
		host, err := applicationhost.New(ctx, applicationhost.Config{Store: db, Applications: []plugin.Application{git}, BackgroundCapabilities: r.BackgroundCapabilities})
		check(err)
		defer host.Stop(context.Background())
		startAndPoll := func() {
			t.Helper()
			check(host.Start(ctx, plugin.RuntimeStartContext{}))
			select {
			case err := <-git.done:
				check(err)
			case <-ctx.Done():
				t.Fatal("monitor did not finish its SQLite transaction")
			}
		}

		startAndPoll()
		existing := plugin.DomainCommandOptions{RequestID: "stable-request"}
		stale := raw(gitapp.SyncInput{AttemptedAt: 1, Observations: []gitapp.Observation{}})
		_, err = git.domain.Execute(ctx, "git.sync", stale, existing)
		check(err)
		base := db.Snapshot()
		n := rapid.IntRange(1, 4).Draw(t, "unchanged-polls")
		for range n {
			check(host.Stop(ctx))
			startAndPoll()
		}
		idle := db.Snapshot()
		check(os.WriteFile(filepath.Join(worktree, "change.txt"), []byte("one\n"), 0600))
		check(host.Stop(ctx))
		startAndPoll()
		after := db.Snapshot()
		if got := after.Count("application-command-receipt:git.monitor:"); got != 1 {
			t.Fatalf("%d unchanged polls and two changing polls retained %d receipts (expected one explicit request); unchanged revision delta %d", n, got, idle.Revision()-base.Revision())
		}
		if idle.Revision() != base.Revision() {
			t.Fatal("unchanged polls committed new SQLite revisions")
		}
		// A late reconciliation cannot delete a newer observed worktree.
		_, err = git.domain.Execute(ctx, "git.sync", stale, plugin.DomainCommandOptions{})
		check(err)
		_, err = git.domain.Execute(ctx, "git.sync", stale, existing)
		check(err)
		_, err = git.domain.Execute(ctx, "git.sync", raw(gitapp.SyncInput{AttemptedAt: 2, Observations: []gitapp.Observation{}}), existing)
		if err == nil || db.Snapshot().Revision() != after.Revision() {
			t.Fatal("identified retry lost its committed result or accepted different input")
		}
		read := func() gitapp.Activity {
			t.Helper()
			list, err := git.domain.Query(ctx, "git.list", raw(gitapp.PageInput{Limit: 1, IncludeRecentFiles: true}))
			check(err)
			var page gitapp.Page[gitapp.Activity]
			check(json.Unmarshal(list, &page))
			if len(page.Items) != 1 || page.Items[0].Snapshot.Changed != 1 {
				t.Fatal("changed worktree was lost on the next observation")
			}
			return page.Items[0]
		}
		current := read()
		attempted, observed := current.Sync.AttemptedAt, current.Sync.ObservedAt
		period := rapid.Int64Range(60000, 180000).Draw(t, "refresh-interval-ms")
		observe := func(delta int64, failure *string, wantNewEvents int) {
			t.Helper()
			attempted += delta
			o := gitapp.Observation{Root: current.Snapshot.Root, Directories: current.Directories, AttemptedAt: attempted, Error: failure}
			if failure == nil {
				o.Snapshot = &current.Snapshot
				observed = attempted
			}
			before := db.Snapshot().Count("event:")
			_, err := git.domain.Execute(ctx, "git.sync", raw(gitapp.SyncInput{AttemptedAt: attempted, Observations: []gitapp.Observation{o}}), plugin.DomainCommandOptions{})
			check(err)
			got := read()
			if got.Sync.AttemptedAt != attempted || got.Sync.ObservedAt != observed || !reflect.DeepEqual(got.Sync.Error, failure) || !reflect.DeepEqual(got.Snapshot, current.Snapshot) {
				t.Fatalf("incorrect published observation: %+v", got)
			}
			if added := db.Snapshot().Count("event:") - before; added != wantNewEvents {
				t.Fatalf("observation after %dms appended %d lifecycle events, want %d", delta, added, wantNewEvents)
			}
		}
		observe(period, nil, 0)
		// A delayed empty batch between the business change and timestamp refresh
		// must still be fenced by the persisted observation.
		_, err = git.domain.Execute(ctx, "git.sync", raw(gitapp.SyncInput{AttemptedAt: attempted - 1, Observations: []gitapp.Observation{}}), plugin.DomainCommandOptions{})
		check(err)
		read()
		timeout, unavailable := "timeout", "unavailable"
		observe(1, &timeout, 1)
		observe(period, &timeout, 0)
		observe(1, &unavailable, 1)
		observe(1, nil, 1)
		observe(period, nil, 0)
		updates, _, err := db.Snapshot().History([]store.Filter{{
			Sources: []string{"git.monitor"}, SubjectIDs: []string{current.ID}, Types: []string{"entity.updated"},
		}}, 0, 5)
		check(err)
		// One file change plus timeout, changed error and recovery.
		if len(updates) != 4 {
			t.Fatalf("expected four Git updates in history, got %d", len(updates))
		}
	})
}
