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
		var observed plugin.ToolCall
		binding := plugin.ToolBinding{Name: "list_threads", InputSchema: json.RawMessage(`{"type":"object"}`),
			Execute: func(_ context.Context, c plugin.ToolCall) (json.RawMessage, error) {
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
	})
}
