package runtime_test

import (
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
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
		list, err := git.domain.Query(ctx, "git.list", raw(gitapp.PageInput{Limit: 1}))
		check(err)
		var page gitapp.Page[gitapp.Activity]
		check(json.Unmarshal(list, &page))
		if len(page.Items) != 1 || page.Items[0].Snapshot.Changed != 1 {
			t.Fatal("changed worktree was lost on the next observation")
		}
	})
}
