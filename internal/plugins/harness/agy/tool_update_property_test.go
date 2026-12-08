package agy

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"slices"
	"testing"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

type toolReplyWriter struct{ bytes.Buffer }

func (w *toolReplyWriter) Close() error { return nil }

type toolSnapshot struct{ raw json.RawMessage }

func (s *toolSnapshot) Read() json.RawMessage { return s.raw }
func (s *toolSnapshot) Commit(_ context.Context, raw json.RawMessage) error {
	s.raw = slices.Clone(raw)
	return nil
}

func TestAntigravityToolUpdateProperties(test *testing.T) {
	rapidcheck.Check(test, func(t *rapid.T) {
		store := &toolSnapshot{}
		h := &handle{open: plugin.OpenContext{SessionState: store}, state: state{Version: 1,
			Turns: []turn{{PublicExecution: model.PublicExecution{ExecutionID: "exec", Status: "running"}}}}}
		run := &execution{requests: map[string]permission{}, client: &client{in: &toolReplyWriter{}}}
		h.active = run
		send := func(method string, params object, id int) {
			params["sessionId"] = "session"
			raw, err := json.Marshal(params)
			if err != nil {
				t.Fatal(err)
			}
			f := frame{Method: method, Params: raw}
			if id != 0 {
				f.ID = json.RawMessage(fmt.Sprint(id))
			}
			if err := h.event(context.Background(), run, "exec", "session", f); err != nil {
				t.Fatal(err)
			}
		}
		update := func(call object) { send("session/update", object{"update": call}, 0) }
		count := rapid.IntRange(2, 5).Draw(t, "calls")
		commands := make([]string, count)
		kinds := make([]string, count)
		for i := range count {
			commands[i] = fmt.Sprintf("echo line-%d\nprintf 'second line %d'", i, i)
			kinds[i] = "execute"
			if i > 0 {
				kinds[i] = rapid.SampledFrom([]string{"execute", "other"}).Draw(t, "tool-kind")
			}
			field := rapid.SampledFrom([]string{"command_line", "CommandLine"}).Draw(t, "input-field")
			update(object{"toolCallId": fmt.Sprint(i), "sessionUpdate": "tool_call", "kind": kinds[i],
				"title": "Ran command", "status": "in_progress", "rawInput": object{field: commands[i]}})
		}

		// Permission and completion frames arrive in an order independent of their calls.
		for i := count - 1; i >= 0; i-- {
			id := fmt.Sprint(i)
			request := object{"toolCallId": id}
			want := commands[i]
			if rapid.Bool().Draw(t, "direct-input") {
				want += "\necho changed"
				field := rapid.SampledFrom([]string{"command_line", "CommandLine"}).Draw(t, "request-field")
				request["rawInput"] = object{field: want}
			}
			send("session/request_permission", object{"toolCall": request, "options": []object{
				{"optionId": "deny", "kind": "reject_once", "name": "Decline"},
			}}, i+1)
			current, err := decodeState(store.Read())
			if err != nil {
				t.Fatal(err)
			}
			interactions := current.Turns[0].Interactions
			permission := interactions[len(interactions)-1]
			if permission.Description == nil || *permission.Description != want {
				t.Errorf("call %s approval omitted or changed the requested command %q", id, want)
			}
			if err := h.Respond(context.Background(), model.RespondRequest{ExecutionID: "exec", InteractionID: permission.ID, ActionID: permission.Actions[0].ID}); err != nil {
				t.Fatal(err)
			}
		}

		for i := range count {
			id := fmt.Sprint(i)
			code := rapid.IntRange(1, 127).Draw(t, "exit-code")
			hasCode := true
			if i > 0 {
				code = rapid.SampledFrom([]int{0, 1, 2, 127}).Draw(t, "other-exit")
				hasCode = rapid.Bool().Draw(t, "has-exit")
			}
			field := rapid.SampledFrom([]string{"exitCode", "exit_code"}).Draw(t, "output-field")
			info := object{"toolCallId": id, "sessionUpdate": "tool_call_update"}
			if hasCode {
				info["rawOutput"] = object{field: code}
			}
			if rapid.Bool().Draw(t, "combined") {
				info["status"] = "completed"
			}
			update(info)
			update(object{"toolCallId": id, "sessionUpdate": "tool_call_update", "status": "completed"})
			current, err := decodeState(store.Read())
			if err != nil {
				t.Fatal(err)
			}
			want := "completed"
			if kinds[i] == "execute" && hasCode && code != 0 {
				want = "failed"
			}
			if got := current.Turns[0].Blocks[i].Status; got != want {
				t.Errorf("call %s exit %d stored as %s, want %s", id, code, got, want)
			}
		}
	})
}
