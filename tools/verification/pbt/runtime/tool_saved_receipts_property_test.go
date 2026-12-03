package runtime_test

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"testing"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	core "github.com/hupao-creator/Chief/internal/core/runtime"
	"github.com/hupao-creator/Chief/internal/core/store"
	"github.com/hupao-creator/Chief/internal/platform/transport"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

// PBT-MOKU-SAVED-RECEIPTS: internal/services/moku/README.md#native-tool-delivery-and-target-receipts
// Seed already-persisted facts. Opening and reading them requires no native handle.
func TestChiefToolSavedReceiptProperties(t *testing.T) {
	rapidcheck.Check(t, func(t *rapid.T) {
		ctx := context.Background()
		check := func(err error) {
			t.Helper()
			if err != nil {
				t.Fatal(err)
			}
		}
		root, err := os.MkdirTemp("", "chief-saved-receipts-")
		check(err)
		defer os.RemoveAll(root)
		open := func() (*core.Runtime, func()) {
			db, err := store.Open(filepath.Join(root, "state.sqlite"))
			check(err)
			r, err := core.New(ctx, core.Config{Store: db, Harnesses: map[string]plugin.Harness{"fixture": &harness{}}, DataDir: root, DefaultCwd: root})
			check(err)
			return r, func() { check(r.Close(ctx)); check(db.Close()) }
		}
		r, closeProfile := open()
		defer func() { closeProfile() }()
		owner, err := r.EnsureMokuThread(ctx, "fixture", nil, root)
		check(err)
		ids := rapid.Permutation([]string{"t1", "t2", "t3", "t4"}).Draw(t, "target-order")
		execution := "run-" + strconv.Itoa(int(rapid.Uint16().Draw(t, "execution")))
		statuses := []string{model.ToolAccepted, model.ToolRejected, model.ToolUncertain, model.ToolNotCalled}
		var targets, legacy []model.ChiefToolTarget
		var oldResults []map[string]any
		for i, id := range ids {
			target := model.ChiefToolTarget{ReceiptID: owner.ID + "/batch/" + strconv.Itoa(i), ThreadID: id, Status: statuses[i]}
			if target.Status == model.ToolAccepted || target.Status == model.ToolUncertain {
				target.ExecutionID = execution + id
				target.StartedNewExecution = rapid.Bool().Draw(t, "new-execution")
			}
			targets = append(targets, target)
			// Alpha saved successes explicitly. Its other replies carried
			// free-form errors without evidence of native acceptance.
			old := model.ChiefToolTarget{ReceiptID: "alpha/" + strconv.Itoa(i), ThreadID: id, Status: model.ToolUncertain}
			reply := map[string]any{"threadId": id, "ok": false, "error": "no acknowledgement"}
			if target.Status == model.ToolAccepted {
				old.Status, old.ExecutionID, old.StartedNewExecution = model.ToolAccepted, target.ExecutionID, target.StartedNewExecution
				reply = map[string]any{"threadId": id, "ok": true, "executionId": old.ExecutionID, "startedNewExecution": old.StartedNewExecution}
			}
			legacy = append(legacy, old)
			oldResults = append(oldResults, reply)
		}
		args := map[string]any{"target": append(slices.Clone(ids), ids[0]), "prompt": "follow up"}
		batch := raw(map[string]any{"type": "tool-operation", "name": "send_to_thread", "id": "batch", "executionId": "chief-run", "createdAt": 1, "arguments": args, "targetReceipts": targets})
		child := model.ChiefToolTarget{ReceiptID: owner.ID + "/create/0", ThreadID: "child", Status: rapid.SampledFrom(statuses).Draw(t, "child-input-status")}
		if child.Status == model.ToolUncertain || child.Status == model.ToolAccepted {
			child.ExecutionID, child.StartedNewExecution = execution, true
		}
		create := raw(map[string]any{"type": "tool-operation", "name": "create_thread", "id": "create", "executionId": "chief-run", "createdAt": 2,
			"arguments": map[string]any{"target": map[string]any{"fixture": map[string]any{}}}, "targetReceipts": []model.ChiefToolTarget{child}})
		alpha := raw(map[string]any{"type": "tool-operation", "name": "send_to_thread", "id": "alpha", "executionId": "chief-run", "createdAt": 3,
			"arguments": args, "completedAt": 4, "result": map[string]any{"ok": false, "results": oldResults}})
		check(r.UpdateThread(ctx, owner.ID, func(record *model.ThreadRecord) error {
			record.Transcript = []json.RawMessage{batch, create, alpha}
			return nil
		}))
		var firstPage []byte
		for range 2 {
			closeProfile()
			r, closeProfile = open()
			record, err := r.Thread(owner.ID)
			check(err)
			if len(record.Transcript) != 3 || !bytes.Equal(record.Transcript[2], alpha) {
				t.Fatal("recovery rewrote the completed Alpha operation or added an operation")
			}
			var saved struct {
				Interrupted bool
				Result      struct {
					OK      bool
					Results []model.ChiefToolTarget
				}
			}
			check(json.Unmarshal(record.Transcript[0], &saved))
			if !saved.Interrupted || saved.Result.OK || len(saved.Result.Results) != len(targets) {
				t.Fatal("recovered batch lost its partial result")
			}
			for i, result := range saved.Result.Results {
				if result.ReceiptID != targets[i].ReceiptID || result.Status != targets[i].Status || result.ThreadID != targets[i].ThreadID || result.ExecutionID != targets[i].ExecutionID {
					t.Fatalf("recovered tool result changed target %d: %+v", i, result)
				}
			}
			page, err := r.ReadThreadContent(ctx, owner.ID, transport.ContentScope{Kind: "moku-conversation"}, nil)
			check(err)
			var view struct {
				Messages []struct {
					TargetReceipts []model.ChiefToolTarget
					Dispatch       *struct{ StartedThreadID string }
				}
			}
			check(json.Unmarshal(page.Value, &view))
			if len(view.Messages) != 3 || !slices.Equal(view.Messages[0].TargetReceipts, targets) ||
				!slices.Equal(view.Messages[1].TargetReceipts, []model.ChiefToolTarget{child}) || !slices.Equal(view.Messages[2].TargetReceipts, legacy) {
				t.Fatalf("readback changed saved associations: %s", page.Value)
			}
			dispatch := view.Messages[1].Dispatch
			if dispatch == nil || (dispatch.StartedThreadID == child.ThreadID) != (child.Status == model.ToolAccepted) {
				t.Fatal("child creation and first-input acceptance were conflated")
			}
			if firstPage != nil && !bytes.Equal(firstPage, page.Value) {
				t.Fatal("second open changed the conversation")
			}
			firstPage = page.Value
		}
	})
}
