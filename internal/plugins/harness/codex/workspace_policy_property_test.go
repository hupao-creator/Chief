package codex

import (
	"slices"
	"testing"

	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

// Exercise successive native turn payloads using the same settings, including
// the empty grant after a previously authorized detached turn.
func TestManagedTurnPolicyProperties(t *testing.T) {
	rapidcheck.Check(t, func(t *rapid.T) {
		configured := rapid.Permutation([]string{"/project/assets", "/project/notes"}).Draw(t, "configured roots")
		configured = configured[:rapid.IntRange(0, len(configured)).Draw(t, "root count")]
		network := rapid.Bool().Draw(t, "network")
		policy := Map{"type": "workspaceWrite", "writableRoots": configured, "networkAccess": network,
			"excludeTmpdirEnvVar": true, "excludeSlashTmp": false}
		settings := Map{"sandboxPolicy": policy, "approvalPolicy": "on-request"}
		extra := []string{"/repo/worktrees/task", "/repo/objects", "/repo/packed-refs.lock"}
		for _, grant := range [][]string{extra, {}, extra} {
			params := turnSettings(settings, grant)
			got := obj(params["sandboxPolicy"])
			want := append(slices.Clone(configured), grant...)
			roots, ok := csSlice(got["writableRoots"])
			if !ok || len(roots) != len(want) || got["networkAccess"] != network || got["excludeTmpdirEnvVar"] != true ||
				got["excludeSlashTmp"] != false || params["approvalPolicy"] != "on-request" {
				t.Fatal("native policy changed", params, want)
			}
			for i, root := range roots {
				if root != want[i] {
					t.Fatal("wrong writable root", root, want[i])
				}
			}
			implicit := obj(turnSettings(Map{}, grant)["sandboxPolicy"])
			implicitRoots, ok := csSlice(implicit["writableRoots"])
			if implicit["type"] != "workspaceWrite" || !ok || len(implicitRoots) != len(grant) {
				t.Fatal("implicit sandbox inherited stale roots", implicit)
			}
		}
	})
}
