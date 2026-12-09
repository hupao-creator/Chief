package opencode

import (
	"fmt"
	"net/http"
	"testing"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

// The transport callback places a cancellation between the native request
// and its HTTP receipt, while Respond has released the Thread's state lock.
func TestOpenCodeFormWithdrawalProperties(test *testing.T) {
	rapidcheck.Check(test, func(t *rapid.T) {
		ctx := test.Context()
		store := &reviewSessionStore{}
		state, err := DecodeState(nil)
		if err != nil {
			t.Fatal(err)
		}
		state.NativeSessionID = "root"
		if err = state.Begin("exec", 1); err != nil {
			t.Fatal(err)
		}
		native := &Runtime{ctx: ctx, URL: "http://peer", bridge: &Bridge{current: map[string]*registration{"root": {}}}}
		thread := &Thread{state: state, native: native, life: ctx, observed: map[string]bool{"root": true}, open: plugin.OpenContext{SessionState: store}}
		target := rapid.SampledFrom([]string{"first", "second"}).Draw(t, "form")
		other := "first"
		if target == other {
			other = "second"
		}
		send := func(kind string, data Object) error {
			data["sessionID"] = "root"
			return thread.acceptEvent(ctx, Event{Type: kind, Data: data}, true)
		}
		for _, id := range []string{"first", "second"} {
			err = send("form.created", Object{"form": Object{"id": id, "sessionID": "root", "title": id, "fields": []any{Object{"key": "note", "type": "string"}}}})
			if err != nil {
				t.Fatal(err)
			}
		}
		req := model.RespondRequest{ExecutionID: "exec", ActionID: "submit"}
		before, err := (StateAdapter{}).Project(store.Read())
		if err != nil || before.LatestExecution == nil || len(before.LatestExecution.Interactions) != 2 {
			t.Fatalf("open forms %+v err %v", before, err)
		}
		for _, form := range before.LatestExecution.Interactions {
			if form.Title == target {
				req.InteractionID = form.ID
			}
		}
		if req.InteractionID == "" {
			t.Fatal("target form not published")
		}
		order := rapid.SampledFrom([]string{"before", "in flight", "event delayed", "accepted"}).Draw(t, "native cancellation")
		cancelForm := func() error { return send("form.cancelled", Object{"id": target}) }
		if order == "before" {
			if err = cancelForm(); err != nil {
				t.Fatal(err)
			}
		}
		requests := 0
		rejectedStatus := rapid.SampledFrom([]int{http.StatusNotFound, http.StatusConflict}).Draw(t, "closed form HTTP status")
		native.client = &http.Client{Transport: quotaTransport(func(r *http.Request) (*http.Response, error) {
			requests++
			if r.URL.Path != "/api/session/root/form/"+target+"/reply" || r.Method != "POST" {
				return nil, fmt.Errorf("unexpected request %s %s", r.Method, r.URL.Path)
			}
			if order == "in flight" {
				if err := cancelForm(); err != nil {
					return nil, err
				}
			}
			if order != "accepted" {
				return quotaReply(rejectedStatus, Object{"message": "form no longer pending"})
			}
			return &http.Response{StatusCode: http.StatusNoContent, Body: http.NoBody}, nil
		})}
		err = thread.Respond(ctx, req)
		calls := 1
		if order == "before" {
			calls = 0
		}
		if (err == nil) != (order == "accepted") || requests != calls {
			t.Fatalf("%s: Respond err %v, HTTP attempts %d, expected %d", order, err, requests, calls)
		}
		if order == "event delayed" {
			if err = cancelForm(); err != nil {
				t.Fatal(err)
			}
		}
		after, err := (StateAdapter{}).Project(store.Read())
		if err != nil || after.LatestExecution == nil {
			t.Fatalf("after reply %+v, %v", after, err)
		}
		pending := after.LatestExecution.Interactions
		if after.LatestExecution.Status != "waiting-for-user" || len(pending) != 1 || pending[0].Title != other {
			t.Fatalf("remaining execution %+v, want only %s pending", after.LatestExecution, other)
		}
		if err = thread.Respond(ctx, req); err == nil || requests != calls {
			t.Fatalf("stale answer attempted again: %d requests, err %v", requests, err)
		}
	})
}
