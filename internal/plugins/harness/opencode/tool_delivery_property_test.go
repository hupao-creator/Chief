package opencode

import (
	"context"
	"encoding/json"
	"testing"

	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

// PBT-OPENCODE-TOOL-IDENTITY: README.md#chief-tool-delivery
func TestOpenCodeToolIdentityProperties(t *testing.T) {
	rapidcheck.Check(t, func(t *rapid.T) {
		ctx := context.Background()
		root := "ses_root"
		message := rapid.StringMatching("msg_[A-Za-z0-9]{1,16}").Draw(t, "assistant-message")
		call := rapid.StringMatching("call_[A-Za-z0-9]{1,16}").Draw(t, "tool-use")
		entered, resume := make(chan struct{}), make(chan struct{})
		var observed plugin.ToolCall
		binding := plugin.ToolBinding{Name: "list_threads", InputSchema: json.RawMessage(`{"type":"object"}`),
			Execute: func(_ context.Context, c plugin.ToolCall) (json.RawMessage, error) {
				if c.CallID == "in-flight" {
					close(entered)
					<-resume
					return json.RawMessage(`["old"]`), nil
				}
				observed = c
				return json.RawMessage(`[]`), nil
			}}
		thread := &Thread{state: &State{}, open: plugin.OpenContext{Injection: &plugin.Injection{Tools: &plugin.ToolInjection{Mode: "extend", Bindings: []plugin.ToolBinding{binding}}}}}
		if err := thread.state.Begin("first", 1); err != nil {
			t.Fatal(err)
		}
		thread.state.Messages = []*Message{{Role: "assistant", NativeSessionID: root, NativeMessageID: message, ExecutionID: "first"}}
		b := &Bridge{Directory: "fixture", current: map[string]*registration{}, versions: map[string]*registration{}, parents: map[string]string{}}
		register := func() int {
			revision, err := b.Configure(root, thread.bridge(nil))
			if err != nil {
				t.Fatal(err)
			}
			return revision
		}
		// Versions never fetched by a native helper have no outstanding users.
		for range rapid.IntRange(2, 8).Draw(t, "unpublished-refreshes") {
			register()
			if len(b.versions) != 1 {
				t.Fatal("retained a superseded unpublished registration")
			}
		}
		send := func(session, msg, toolID string, rev int, wantExecution string) string {
			observed = plugin.ToolCall{}
			_, _, err := b.invoke(ctx, "/tool", Object{"rootSessionID": root, "sessionID": session, "revision": rev,
				"name": binding.Name, "messageID": msg, "callId": toolID, "arguments": Object{}})
			if err != nil || observed.DeliveryKey == "" || observed.CallID != toolID || observed.ExecutionID != wantExecution {
				t.Fatalf("incorrect callback ownership: %+v, %v", observed, err)
			}
			return observed.DeliveryKey
		}
		first := register()
		for _, lease := range []string{"first-reader", "second-reader"} {
			if _, _, err := b.invoke(ctx, "/configuration", Object{"lease": lease}); err != nil {
				t.Fatal(err)
			}
		}
		key := send(root, message, call, first, "first")
		fallback := send(root, "", call, first, "first")
		thread.state.Settle("first", "completed", 2, "")
		if err := thread.state.Begin("second", 3); err != nil {
			t.Fatal(err)
		}
		next := register()
		if key != send(root, message, call, next, "first") || key == send(root, message+"2", call, next, "second") ||
			key == send("ses_child", message, call, next, "second") || key == send(root, message, call+"2", next, "first") ||
			fallback != send(root, "", call, first, "first") || fallback == send(root, "", call, next, "second") {
			t.Fatal("message, native session or registration lost its identity")
		}
		release := func(revision int, lease string) {
			t.Helper()
			if _, _, err := b.invoke(ctx, "/release-configuration", Object{"rootSessionID": root, "revision": revision, "lease": lease}); err != nil {
				t.Fatal(err)
			}
		}
		release(first, "first-reader")
		release(first, "first-reader")
		if len(b.versions) != 2 || send(root, message, call, first, "first") != key {
			t.Fatal("released another reader's registration")
		}
		done := make(chan bool, 1)
		go func() {
			result, code, err := b.invoke(ctx, "/tool", Object{"rootSessionID": root, "sessionID": root, "revision": first,
				"name": binding.Name, "messageID": message, "callId": "in-flight", "arguments": Object{}})
			done <- err == nil && code == 200 && string(result.(Object)["value"].(json.RawMessage)) == `["old"]`
		}()
		select {
		case <-entered:
		case <-done:
			t.Fatal("old executor was released before its reader")
		}
		release(first, "second-reader")
		close(resume)
		if !<-done {
			t.Fatal("retirement interrupted an admitted old callback")
		}
		release(next, "first-reader")
		if len(b.versions) != 1 || send(root, message, call, next, "first") != key {
			t.Fatal("retired registration or current callback has the wrong lifetime")
		}
	})
}
