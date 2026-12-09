package codex

import (
	"fmt"
	"slices"
	"strconv"
	"testing"

	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

func TestCodexRequestWithdrawalProperties(test *testing.T) {
	rapidcheck.Check(test, func(t *rapid.T) {
		state := StageExecution(EmptyState(1), "exec", nil, 2, nil)
		n := NativeSession{id: "thread", turnID: "turn", executionID: "exec", pending: map[string]*nativePending{}, emit: func(e Map) { state = ReduceEvent(state, "exec", e) }}
		var wireIDs []any
		var titles []string
		base := rapid.IntRange(1, 1000).Draw(t, "base request ID")
		for i := range rapid.IntRange(2, 6).Draw(t, "requests") {
			// A string and a number with the same spelling are distinct RPC IDs.
			var wire any = float64(base + i/2)
			if i%2 == 1 {
				wire = strconv.Itoa(base + i/2)
			}
			wireIDs = append(wireIDs, wire)
			title := fmt.Sprintf("Review request %d", i)
			titles = append(titles, title)
			method := rapid.SampledFrom([]string{"item/commandExecution/requestApproval", "item/fileChange/requestApproval", "mcpServer/elicitation/request"}).Draw(t, "method")
			params := Map{"threadId": "thread", "turnId": "turn", "itemId": fmt.Sprintf("item-%d", i)}
			if method == "mcpServer/elicitation/request" {
				params["mode"] = "form"
				params["message"] = title
				params["serverName"] = "fixture"
				params["requestedSchema"] = Map{"type": "object", "properties": Map{}}
			} else {
				params["reason"] = title
			}
			n.notification(method, params, wire)
		}
		check := func() {
			t.Helper()
			exec := obj(ProjectObservation(state)["latestExecution"])
			var got []string
			for _, row := range arr(exec["interactions"]) {
				got = append(got, str(obj(row)["title"]))
			}
			status := "running"
			if len(titles) > 0 {
				status = "waiting-for-user"
			}
			if exec["status"] != status || !slices.Equal(got, titles) {
				t.Fatalf("public execution %v, want %s with %v", exec, status, titles)
			}
		}
		check()
		for len(wireIDs) > 0 {
			i := rapid.IntRange(0, len(wireIDs)-1).Draw(t, "withdraw index")
			id := wireIDs[i]
			n.notification("serverRequest/resolved", Map{"threadId": "other", "requestId": id}, nil)
			check()
			// Native serverRequest/resolved carries the thread and RPC ID.
			for range rapid.IntRange(1, 3).Draw(t, "withdraw copies") {
				n.notification("serverRequest/resolved", Map{"threadId": "thread", "requestId": id}, nil)
			}
			wireIDs = slices.Delete(wireIDs, i, i+1)
			titles = slices.Delete(titles, i, i+1)
			check()
		}
	})
}
