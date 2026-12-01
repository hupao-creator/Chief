package runtime_test

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/services/workspaces"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

func TestUnpublishedWorktreeProperties(test *testing.T) {
	test.Setenv("GIT_CONFIG_GLOBAL", os.DevNull)
	test.Setenv("GIT_CONFIG_NOSYSTEM", "1")
	rapidcheck.Check(test, func(t *rapid.T) {
		check := func(err error) {
			t.Helper()
			if err != nil {
				t.Fatal(err)
			}
		}
		tmp, err := filepath.EvalSymlinks(test.TempDir())
		check(err)
		repo := filepath.Join(tmp, "Ledger ")
		sub := rapid.SampledFrom([]string{"sub ", "外部", "path-with-dash"}).Draw(t, "selected-subdirectory")
		base := filepath.Join(repo, sub)
		check(os.MkdirAll(base, 0700))
		git := func(args ...string) string {
			cmd := exec.Command("git", args...)
			cmd.Dir = repo
			out, err := cmd.CombinedOutput()
			if err != nil {
				t.Fatalf("git %q: %v: %s", args, err, out)
			}
			return strings.TrimSuffix(string(out), "\n")
		}
		git("init", "-q")
		check(os.WriteFile(filepath.Join(base, "tracked"), []byte("base"), 0600))
		git("add", ".")
		git("-c", "user.name=fixture", "-c", "user.email=test@example.invalid", "commit", "-qm", "fixture")
		head := git("rev-parse", "HEAD")
		path := filepath.Join(tmp, "owners.json")
		git("config", "fixture.registry", path)
		// The hook runs after Git registers the actual checkout, before PrepareForStart returns.
		check(os.WriteFile(filepath.Join(repo, ".git", "hooks", "post-checkout"), []byte("#!/bin/sh\nf=$(git config fixture.registry) && cp -p \"$f\" \"$f.registered\"\n"), 0700))
		ctx := context.Background()
		manager := workspaces.New(workspaces.Paths{RegistryPath: path})
		if errs := manager.RehydratePersistedOwners(ctx, nil); len(errs) != 0 {
			t.Fatal(errs)
		}
		owner := "unpublished"
		options := &model.WorktreeOptions{Name: "review"}
		first, err := manager.PrepareForStart(ctx, base, owner, options, nil)
		check(err)
		root := filepath.Dir(first.Worktree.Cwd)
		check(os.Remove(filepath.Join(repo, ".git", "hooks", "post-checkout")))
		check(os.WriteFile(filepath.Join(root, "user-notes"), []byte("keep exactly"), 0600))
		if filepath.Base(root) != "review" || first.Worktree.Cwd != filepath.Join(root, sub) {
			t.Fatal(first)
		}
		for stage, registryPath := range []string{path + ".registered", path} {
			before, err := os.ReadFile(registryPath)
			check(err)
			var evidence struct {
				Creations []struct{ OwnerThreadID, BaseCwd, Root, ExecutionCwd, ExpectedHeadOID string }
				Entries   []struct {
					OwnerThreadID, CreationHeadOID string
					Snapshot                       struct{ Root, ExecutionCwd, BaseRoot string }
				}
			}
			check(json.Unmarshal(before, &evidence))
			if stage == 0 {
				if len(evidence.Creations) != 1 {
					t.Fatal(string(before))
				}
				i := evidence.Creations[0]
				if i.OwnerThreadID != owner || i.BaseCwd != base || i.Root != root || i.ExecutionCwd != first.Worktree.Cwd || i.ExpectedHeadOID != head {
					t.Fatal(i)
				}
			} else {
				if len(evidence.Entries) != 1 || len(evidence.Creations) != 0 {
					t.Fatal(string(before))
				}
				p := evidence.Entries[0]
				if p.OwnerThreadID != owner || p.CreationHeadOID != head || p.Snapshot.Root != root || p.Snapshot.ExecutionCwd != first.Worktree.Cwd || p.Snapshot.BaseRoot != repo {
					t.Fatal(p)
				}
			}
			var reopened *workspaces.Manager
			for pass := 0; pass < 2; pass++ {
				reopened = workspaces.New(workspaces.Paths{RegistryPath: registryPath})
				var failures []workspaces.RecoveryFailure
				if pass == 0 {
					failures = reopened.RehydratePersistedOwners(ctx, nil)
				} else {
					failures = reopened.RehydrateOwners(ctx, nil)
				}
				if len(failures) != 0 {
					t.Fatal(failures)
				}
				after, err := os.ReadFile(registryPath)
				check(err)
				if !bytes.Equal(before, after) {
					t.Fatalf("changed unpublished evidence: %s -> %s", before, after)
				}
				_, err = reopened.AuthorizeWrite(ctx, workspaces.AuthorizationRequest{OwnerThreadID: owner, BaseCwd: base, Worktree: first.Worktree})
				if err == nil {
					t.Fatal("unpublished checkout granted authority")
				}
			}
			retry, err := reopened.PrepareForStart(ctx, base, "new-owner", options, nil)
			check(err)
			if !retry.WorktreeNameAdjusted || retry.Worktree.Cwd == first.Worktree.Cwd {
				t.Fatal(retry)
			}
			contents, err := os.ReadFile(filepath.Join(root, "user-notes"))
			check(err)
			if string(contents) != "keep exactly" || !strings.Contains(git("worktree", "list", "--porcelain", "-z"), "worktree "+root+"\x00") {
				t.Fatal("lost original registered checkout")
			}
		}
	})
}
