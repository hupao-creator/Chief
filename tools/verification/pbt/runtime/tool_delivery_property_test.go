package runtime_test

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"sync"
	"testing"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	core "github.com/hupao-creator/Chief/internal/core/runtime"
	"github.com/hupao-creator/Chief/internal/core/store"
	"github.com/hupao-creator/Chief/internal/platform/transport"
	"github.com/hupao-creator/Chief/internal/services/moku"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

// PBT-MOKU-TOOL-DELIVERY: internal/services/moku/README.md#native-tool-delivery-and-target-receipts
func TestChiefToolDeliveryProperties(t *testing.T) {
	rapidcheck.Check(t, func(t *rapid.T) {
		check := func(err error) {
			t.Helper()
			if err != nil {
				t.Fatal(err)
			}
		}
		root, err := os.MkdirTemp("", "chief-tool-delivery-")
		check(err)
		defer os.RemoveAll(root)
		db, err := store.Open(filepath.Join(root, "state.sqlite"))
		check(err)
		defer db.Close()
		ctx := context.Background()
		peer := &toolCrashPeer{}
		harnesses := map[string]plugin.Harness{"fixture": peer}
		r, err := core.New(ctx, core.Config{Store: db, Harnesses: harnesses, DataDir: root, DefaultCwd: root})
		check(err)
		defer r.Close(ctx)
		task, err := create(r)
		check(err)
		owner, err := r.EnsureMokuThread(ctx, "fixture", nil, root)
		check(err)
		prompt := rapid.StringMatching("[A-Za-z]{2,16}").Draw(t, "input")
		input := model.AgentInput{Parts: []model.AgentInputPart{{Kind: "text", Text: "delegate"}}}
		c, tool := openChiefTool(t, ctx, r, root, harnesses, &peer.injectedToolPeer, input, "send_to_thread")
		defer c.Stop(ctx)

		ids := []string{task.Record.ID, "missing-target", task.Record.ID}
		args := raw(map[string]any{"prompt": prompt, "target": ids})
		first := plugin.ToolCall{DeliveryKey: "delivery-1", CallID: "native", Arguments: args}
		n := rapid.IntRange(2, 8).Draw(t, "concurrent-copies")
		results := make([]json.RawMessage, n)
		errs := make([]error, n)
		start := make(chan struct{})
		var group sync.WaitGroup
		for i := range results {
			group.Add(1)
			go func() {
				defer group.Done()
				<-start
				results[i], errs[i] = tool.Execute(ctx, first)
			}()
		}
		close(start)
		group.Wait()
		for i := range results {
			check(errs[i])
			if !bytes.Equal(results[0], results[i]) {
				t.Fatal("duplicate changed target results")
			}
		}
		// A new wire ordering can replay the same native call. A conflicting
		// payload must never replace the saved result or reach another target.
		reordered := first
		reordered.Arguments = raw(struct {
			Target []string `json:"target"`
			Prompt string   `json:"prompt"`
		}{ids, prompt})
		replayed, err := tool.Execute(ctx, reordered)
		check(err)
		if !bytes.Equal(replayed, results[0]) {
			t.Fatal("durable replay changed response")
		}
		conflict := first
		conflict.Arguments = raw(map[string]any{"target": ids, "prompt": prompt + "!"})
		if _, err := tool.Execute(ctx, conflict); err == nil {
			t.Fatal("conflicting identity admitted")
		}
		other := first
		other.DeliveryKey = "delivery-2"
		_, err = tool.Execute(ctx, other)
		check(err)
		read := func() []model.ChiefToolTarget {
			record, err := r.Thread(owner.ID)
			check(err)
			targets := []model.ChiefToolTarget{}
			for _, raw := range record.Transcript {
				var row struct {
					Name           string
					TargetReceipts []model.ChiefToolTarget
				}
				check(json.Unmarshal(raw, &row))
				if row.Name == "send_to_thread" {
					targets = append(targets, row.TargetReceipts...)
				}
			}
			return targets
		}
		targets := read()
		if len(targets) != 4 {
			t.Fatalf("two logical operations produced %d target receipts", len(targets))
		}
		seen := map[string]bool{}
		for i, target := range targets {
			if target.ReceiptID == "" || seen[target.ReceiptID] {
				t.Fatal("receipt identity missing or reused")
			}
			seen[target.ReceiptID] = true
			if i%2 == 0 {
				if target.Status != model.ToolAccepted || target.ThreadID != task.Record.ID || target.ExecutionID != task.Execution.ExecutionID {
					t.Fatal("missing actual acceptance or execution")
				}
			} else if target.Status != model.ToolRejected || target.ThreadID != "missing-target" || target.ExecutionID != "" {
				t.Fatal("invalid target claimed admission")
			}
		}
		page, err := r.ReadThreadContent(ctx, owner.ID, transport.ContentScope{Kind: "moku-conversation"}, nil)
		check(err)
		for _, target := range targets {
			if !bytes.Contains(page.Value, []byte(target.ReceiptID)) {
				t.Fatal("conversation cannot locate a target receipt")
			}
		}
		record, err := r.Thread(owner.ID)
		check(err)
		oldExec := record.Observation.LatestExecution.ExecutionID
		check(r.InterruptThread(ctx, owner.ID))
		check(c.Submit(ctx, moku.SubmitRequest{Input: input}))
		stale := first
		stale.ExecutionID = oldExec
		historical, err := tool.Execute(ctx, stale)
		check(err)
		if !bytes.Equal(historical, results[0]) {
			t.Fatal("lost historical receipt")
		}
		stale.DeliveryKey = "new-call-on-retired-turn"
		if _, err := tool.Execute(ctx, stale); err == nil {
			t.Fatal("stale registration reached a successor")
		}
		_, err = tool.Execute(ctx, first)
		check(err)
		var native state
		receiver, err := r.Thread(task.Record.ID)
		check(err)
		check(json.Unmarshal(receiver.SessionState, &native))
		want := []string{"hello", prompt, prompt, prompt}
		if !bytes.Equal(raw(native.Messages), raw(want)) {
			t.Fatalf("native received %v", native.Messages)
		}
		if len(read()) != 6 {
			t.Fatal("new execution reused old native receipt")
		}
	})
}
