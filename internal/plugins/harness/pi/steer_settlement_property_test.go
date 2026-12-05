package pi

import (
	"fmt"
	"testing"

	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

// Feed the ordered reader and its prompt-response callback separately. Pi can
// finish a physical run while Chief still holds the execution's steer reservation.
func TestPiSteerSettlementProperties(test *testing.T) {
	rapidcheck.Check(test, func(t *rapid.T) {
		session := &Session{}
		run, err := session.begin(nil)
		if err != nil {
			t.Fatal(err)
		}
		assistant := func(label string) Completion {
			reason := rapid.SampledFrom([]string{"stop", "aborted", "error"}).Draw(t, label+" reason")
			message := map[string]any{"role": "assistant", "content": label, "stopReason": reason}
			want := Completion{Status: "completed", Text: label, FinishReason: "stop"}
			switch reason {
			case "aborted":
				want.Status = "interrupted"
				want.FinishReason = "other"
			case "error":
				want.Status = "failed"
				want.FinishReason = "other"
				want.Error = "provider unavailable"
				message["errorMessage"] = want.Error
			}
			session.receive(map[string]any{"type": "message_end", "message": message})
			session.receive(map[string]any{"type": "agent_end", "messages": []any{message}})
			return want
		}
		settle := func() { session.receive(map[string]any{"type": "agent_settled"}) }
		outstanding := func() {
			t.Helper()
			select {
			case got := <-run.completed:
				t.Fatalf("premature settlement %+v", got)
			default:
			}
		}
		var want Completion
		for i := range rapid.IntRange(1, 4).Draw(t, "assistant turns") {
			want = assistant(fmt.Sprintf("original-%d", i))
			outstanding()
		}
		steer, err := session.reserveSteer(run)
		if err != nil {
			t.Fatal(err)
		}
		disposition := rapid.SampledFrom([]string{"handled", "queued", "started"}).Draw(t, "disposition")
		// A 'started' ACK follows the previous physical run's settlement;
		// a 'queued' one joins live work. A handled input produces no new work.
		settled := disposition == "started" || disposition == "handled" && rapid.Bool().Draw(t, "settled before handled")
		if settled {
			settle()
			outstanding()
		}
		steer.observe(rpcResult{message: map[string]any{"disposition": disposition}})
		if !steer.resolved || steer.accepted != (disposition != "handled") || (steer.err != nil) != (disposition == "handled") {
			t.Fatalf("%s reply: resolved=%t accepted=%t err=%v", disposition, steer.resolved, steer.accepted, steer.err)
		}
		if disposition != "handled" {
			want = assistant("follow-up")
			settled = false
		}
		if !settled && rapid.Bool().Draw(t, "settle before release") {
			settle()
			settled = true
		}
		outstanding()
		steer.release()
		if !settled {
			outstanding()
			settle()
		}
		select {
		case got := <-run.completed:
			if got.err != nil || got.completion != want {
				t.Fatalf("outcome %+v err %v, want %+v", got.completion, got.err, want)
			}
		default:
			t.Fatal("no terminal result after release and agent_settled")
		}
		settle()
		outstanding()
	})
}
