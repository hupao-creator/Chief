package agy

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"sync"
	"testing"
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

type permissionStore struct {
	mu      sync.Mutex
	raw     json.RawMessage
	changed chan struct{}
}

func (s *permissionStore) Read() json.RawMessage {
	s.mu.Lock()
	defer s.mu.Unlock()
	return slices.Clone(s.raw)
}

func (s *permissionStore) Commit(_ context.Context, raw json.RawMessage) error {
	s.mu.Lock()
	s.raw = slices.Clone(raw)
	s.mu.Unlock()
	select {
	case s.changed <- struct{}{}:
	default:
	}
	return nil
}

func TestAntigravityPermissionStopProperties(test *testing.T) {
	peer, err := filepath.Abs("testdata/permission_peer.py")
	if err != nil {
		test.Fatal(err)
	}
	rapidcheck.Check(test, func(t *rapid.T) {
		dir := test.TempDir()
		store := &permissionStore{changed: make(chan struct{}, 1)}
		n := rapid.IntRange(1, 5).Draw(t, "calls")
		var script []object
		var wantTitles []string
		var ids []int
		for i := range n {
			call := fmt.Sprintf("call-%d", i)
			id := 100 + i
			ids = append(ids, id)
			ask := object{"id": id, "method": "session/request_permission", "params": object{"sessionId": "sess", "toolCall": object{"toolCallId": call, "title": call}, "options": []object{{"optionId": "no", "kind": "reject_once", "name": "Decline"}}}}
			update := object{"method": "session/update", "params": object{"sessionId": "sess", "update": object{"sessionUpdate": "tool_call_update", "toolCallId": call, "status": rapid.SampledFrom([]string{"completed", "failed"}).Draw(t, "terminal-status")}}}
			switch rapid.SampledFrom([]string{"pending", "end-before", "end-after"}).Draw(t, "tool-order") {
			case "pending":
				script = append(script, ask)
				wantTitles = append(wantTitles, call)
			case "end-before":
				script = append(script, update, ask)
			case "end-after":
				script = append(script, ask, update)
			}
		}
		// Keep the reduced one-request trace intact. With multiple calls,
		// a separate user answer competes with both cancellation entry points.
		const answerID, lateID = 99, 999
		var answer model.RespondRequest
		if n > 1 {
			script = append(script, object{"id": answerID, "method": "session/request_permission", "params": object{
				"sessionId": "sess", "toolCall": object{"toolCallId": "answer", "title": "answer"},
				"options": []object{{"optionId": "no", "kind": "reject_once", "name": "Decline"}},
			}})
			script = append(script, script[len(script)-1]) // Duplicate delivery of the same pending RPC.
			wantTitles = append(wantTitles, "answer")
			// The peer opens another request on receipt of session/cancel.
			ids = append(ids, lateID)
		}
		// This last committed tool block witnesses processing of every earlier frame.
		script = append(script, object{"method": "session/update", "params": object{"sessionId": "sess", "update": object{"sessionUpdate": "tool_call", "toolCallId": "barrier", "title": "Ready", "status": "in_progress"}}})
		raw, err := json.Marshal(script)
		if err != nil {
			t.Fatal(err)
		}
		if err = os.WriteFile(filepath.Join(dir, "frames.json"), raw, 0600); err != nil {
			t.Fatal(err)
		}
		adapter := Adapter{host: plugin.HostContext{
			ResolveExecutable: func(context.Context, string, string, string) (string, error) { return peer, nil },
			Environment: func(context.Context) (map[string]string, error) {
				return map[string]string{"HOME": dir, "PATH": os.Getenv("PATH")}, nil
			},
		}}
		ctx, cancel := context.WithTimeout(test.Context(), 10*time.Second)
		defer cancel()
		h, err := adapter.Open(ctx, plugin.OpenContext{SessionState: store, ReadThread: func() model.SessionRecord { return model.SessionRecord{Cwd: dir, Settings: json.RawMessage("{}")} }})
		if err != nil {
			t.Fatal(err)
		}
		defer h.Close()
		done := make(chan error, 1)
		sendCtx, cancelSend := context.WithCancel(ctx)
		defer cancelSend()
		go func() {
			done <- h.Send(sendCtx, plugin.SendRequest{ExecutionID: "exec", Input: model.AgentInput{Parts: []model.AgentInputPart{{Kind: "text", Text: "hello"}}}})
		}()
		for {
			s, err := decodeState(store.Read())
			if err != nil {
				t.Fatal(err)
			}
			if len(s.Turns) == 1 && slices.ContainsFunc(s.Turns[0].Blocks, func(b block) bool { return b.CallID == "barrier" }) {
				var titles []string
				for _, item := range s.Turns[0].Interactions {
					titles = append(titles, item.Title)
					if item.Title == "answer" {
						answer = model.RespondRequest{ExecutionID: "exec", InteractionID: item.ID, ActionID: item.Actions[0].ID}
					}
				}
				if !slices.Equal(titles, wantTitles) {
					t.Fatalf("pending permissions %v, want %v", titles, wantTitles)
				}
				break
			}
			select {
			case <-store.changed:
			case err := <-done:
				t.Fatalf("prompt ended before barrier: %v", err)
			case <-ctx.Done():
				t.Fatal(ctx.Err())
			}
		}
		var answerResult, secondStop chan error
		if n > 1 {
			start := make(chan struct{})
			answerResult, secondStop = make(chan error, 1), make(chan error, 1)
			go func() { <-start; answerResult <- h.Respond(ctx, answer) }()
			go func() { <-start; cancelSend(); secondStop <- h.Interrupt(ctx) }()
			close(start)
		}
		if err = h.Interrupt(ctx); err != nil {
			t.Fatal(err)
		}
		select {
		case <-done:
		case <-ctx.Done():
			t.Fatal(ctx.Err())
		}
		answerOutcome := "selected"
		if n > 1 {
			if err := <-secondStop; err != nil {
				t.Fatal(err)
			}
			if err := <-answerResult; err != nil {
				var stale *plugin.InteractionResponseNotSentError
				if !errors.As(err, &stale) {
					t.Fatal(err)
				}
				answerOutcome = "cancelled"
			}
		}
		observation, err := (projection{}).Project(store.Read())
		if err != nil || observation.LatestExecution == nil || observation.LatestExecution.Status != "interrupted" || len(observation.LatestExecution.Interactions) != 0 {
			t.Fatalf("after Stop: %+v, %v", observation, err)
		}
		wire, err := os.ReadFile(filepath.Join(dir, "received.jsonl"))
		if err != nil {
			t.Fatal(err)
		}
		var replied []int
		stops, answers := 0, 0
		for _, line := range bytes.FieldsFunc(wire, func(r rune) bool { return r == '\n' }) {
			var response struct {
				ID     int
				Method string
				Params struct{ SessionID string }
				Result struct {
					Outcome struct{ Outcome, OptionID string }
				}
			}
			if err = json.Unmarshal(line, &response); err != nil {
				t.Fatal(err)
			}
			if response.Method == "session/cancel" && response.Params.SessionID == "sess" {
				stops++
				continue
			}
			if (response.ID == lateID) != (stops > 0) {
				t.Fatalf("reply to %d arrived after %d session/cancel notifications", response.ID, stops)
			}
			if n > 1 && response.ID == answerID {
				answers++
				got := response.Result.Outcome
				if got.Outcome != answerOutcome || got.Outcome == "selected" && got.OptionID != "no" {
					t.Fatalf("Respond receipt expects %s, peer received %s", answerOutcome, line)
				}
				continue
			}
			if response.Result.Outcome.Outcome != "cancelled" {
				t.Fatalf("unexpected peer receipt %s", line)
			}
			replied = append(replied, response.ID)
		}
		if n > 1 && answers != 1 {
			t.Fatalf("racing user request received %d replies", answers)
		}
		slices.Sort(replied)
		if stops != 1 || !slices.Equal(replied, ids) {
			t.Fatalf("peer received %d session/cancel and cancelled replies %v, want one Stop and exactly %v (pending at Stop %v)", stops, replied, ids, wantTitles)
		}
	})
}
