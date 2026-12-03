package moku

import (
	"context"
	"encoding/json"
	"fmt"
	"slices"
	"strings"
	"testing"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

// PBT-MOKU-WORKSPACE-HINT exercises outgoing message context with a counted catalog source.
func TestWorkspaceHintProperties(t *testing.T) {
	rapidcheck.Check(t, func(t *rapid.T) {
		count := rapid.IntRange(7, 11).Draw(t, "distinct-directories")
		dirs := make([]string, count)
		for i := range dirs {
			dirs[i] = fmt.Sprintf("/project/.Chief/tmp-workspaces/task-%02d", i)
		}
		dirs = rapid.Permutation(dirs).Draw(t, "catalog-ties")

		// All task directories belong to Inbox. Most share a timestamp;
		// the newest, archived task is deliberately last in catalog order.
		rows := []model.OrdinaryThreadSummary{
			{ID: "elsewhere", Cwd: "/ordinary-project", UpdatedAt: 10},
			{ID: "older-duplicate", Cwd: dirs[1], UpdatedAt: 1},
		}
		for i, dir := range dirs[1:] {
			rows = append(rows, model.OrdinaryThreadSummary{ID: fmt.Sprint(i), Cwd: dir, UpdatedAt: 2})
		}
		rows = append(rows, model.OrdinaryThreadSummary{ID: "newest", Cwd: dirs[0], UpdatedAt: 3, Archived: true})
		reads := 0
		c := &Coordinator{applied: &SessionConfiguration{}, config: Configuration{
			OrdinaryThreadSummaries: func(context.Context) ([]model.OrdinaryThreadSummary, error) {
				reads++
				return slices.Clone(rows), nil
			},
		}}
		check := func(input model.AgentInput, scope *string, want []string, partial bool, wantReads int) {
			t.Helper()
			entries, err := c.sendContext(context.Background(), input, nil, scope)
			if err != nil {
				t.Fatal(err)
			}
			var paths []string
			var workspace string
			for _, entry := range entries {
				if entry.ID == "workspace" {
					workspace = entry.Content
					for line := range strings.SplitSeq(workspace, "\n") {
						if quoted, ok := strings.CutPrefix(line, "- "); ok {
							var path string
							if err := json.Unmarshal([]byte(quoted), &path); err != nil {
								t.Fatal(err)
							}
							paths = append(paths, path)
						}
					}
				}
			}
			if !slices.Equal(paths, want) || strings.Contains(workspace, "(partial list)") != partial || reads != wantReads {
				t.Fatalf("workspace %q with %d catalog reads, want directories %v, partial=%v, reads=%d", workspace, reads, want, partial, wantReads)
			}
		}
		input := textInput("work on the task")
		scope := "inbox"
		check(input, nil, nil, false, 0)
		mentioned := textInput("work in the mentioned directories")
		for _, dir := range []string{dirs[1], dirs[0], dirs[1]} {
			mentioned.Parts = append(mentioned.Parts, model.AgentInputPart{Kind: "mention", PathType: "directory", Path: dir})
		}
		check(mentioned, &scope, []string{dirs[1], dirs[0]}, false, 0)
		check(input, &scope, dirs[:min(count, 8)], count > 8, 1)
	})
}
