package claude

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strconv"
	"testing"

	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

type receiptTransport struct{ bridge *ToolBridge }

func (t receiptTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	recorder := httptest.NewRecorder()
	t.bridge.handleRequest(recorder, request)
	return recorder.Result(), nil
}

// PBT-CLAUDE-TOOL-IDENTITY: README.md#chief-tool-delivery
func TestClaudeToolIdentityProperties(t *testing.T) {
	rapidcheck.Check(t, func(t *rapid.T) {
		ctx := context.Background()
		var observed plugin.ToolCall
		binding := plugin.ToolBinding{Name: "list_threads", Execute: func(_ context.Context, call plugin.ToolCall) (json.RawMessage, error) {
			observed = call
			return json.RawMessage(`[]`), nil
		}}
		b := &ToolBridge{token: "fixture", tools: map[string]plugin.ToolBinding{binding.Name: binding}}
		if err := b.Activate(ctx, "owner"); err != nil {
			t.Fatal(err)
		}
		defer b.Deactivate()
		options := MCPOptions{Endpoint: "http://fixture/tool-call", Token: b.token, HTTPClient: &http.Client{Transport: receiptTransport{b}}}
		send := func(pipe, wireID, use string) string {
			params, err := json.Marshal(map[string]any{"name": binding.Name, "arguments": map[string]any{}, "_meta": map[string]string{"claudecode/toolUseId": use}})
			if err != nil {
				t.Fatal(err)
			}
			observed = plugin.ToolCall{}
			peer := mcpPeer{connectionID: pipe, options: options}
			peer.handle(ctx, mcpRequest{Method: "tools/call", ID: json.RawMessage(wireID), Params: params})
			if observed.ExecutionID != "owner" || observed.DeliveryKey == "" || (use != "" && observed.CallID != use) {
				t.Fatalf("missing native call identity: %+v", observed)
			}
			return observed.DeliveryKey
		}
		use := rapid.StringMatching("[a-zA-Z0-9_-]{1,24}").Draw(t, "tool-use-id")
		n := strconv.Itoa(int(rapid.Uint16().Draw(t, "rpc-id")))
		quoted := strconv.Quote(n)
		native := send("a", n, use)
		fallback := send("a", n, "")
		if native != send("b", quoted, use) || native == send("a", n, use+"2") ||
			fallback == native || fallback != send("a", n, "") || fallback == send("b", n, "") || fallback == send("a", quoted, "") {
			t.Fatal("tool use or connection-scoped RPC identity changed")
		}
	})
}
