package codex

import (
	"fmt"
	"strings"
	"testing"

	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

// PBT-CODEX-TURN-OUTPUT checks the same wire trace against two consumers.
// The conversation retains individual items. Completion selects a deliverable.
func TestCodexTurnOutputProperties(t *testing.T) {
	rapidcheck.Check(t, func(t *rapid.T) {
		state := StageExecution(EmptyState(1), "execution", nil, 2, nil)
		n := &NativeSession{id: "thread", turnID: "turn", executionID: "execution",
			completedMessages: map[string]bool{}, answer: &completionText{},
			emit: func(e Map) { state = ReduceEvent(state, "execution", e) }}
		send := func(method string, p Map) {
			p["threadId"], p["turnId"] = "thread", "turn"
			n.notification(method, p, nil)
		}
		var items []any
		wantText := map[string]string{}
		confirmed := map[string]bool{}
		message := func(id, phase, text string) {
			item := Map{"id": id, "type": "agentMessage", "phase": phase, "text": text}
			items = append(items, item)
			send("item/started", Map{"item": Map{"id": id, "type": "agentMessage", "phase": phase}})
			send("item/agentMessage/delta", Map{"itemId": id, "delta": text})
			wantText[id] = text
			if rapid.Bool().Draw(t, "item completed") {
				send("item/completed", Map{"item": item})
				confirmed[id] = true
			}
		}

		for i := range rapid.IntRange(1, 4).Draw(t, "notes") {
			message(fmt.Sprintf("note%d", i), rapid.SampledFrom([]string{"", "commentary"}).Draw(t, "note phase"), "Checking")
		}
		tool := Map{"type": "commandExecution", "id": "cmd", "command": "true"}
		items = append(items, tool)
		send("item/completed", Map{"item": tool})
		var final, legacy []string
		for i := range rapid.IntRange(0, 4).Draw(t, "answers") {
			phase := rapid.SampledFrom([]string{"", "commentary", "final_answer"}).Draw(t, "answer phase")
			text := fmt.Sprintf("result %d", i)
			message(fmt.Sprintf("msg%d", i), phase, text)
			switch phase {
			case "final_answer":
				final = append(final, text)
			case "":
				legacy = append(legacy, text)
			}
		}
		outcome := rapid.SampledFrom([]string{"completed", "interrupted", "failed"}).Draw(t, "outcome")
		cut := rapid.IntRange(0, len(items)).Draw(t, "snapshot suffix")
		send("turn/completed", Map{"turn": Map{"id": "turn", "status": outcome, "items": items[cut:]}})
		if final == nil {
			final = legacy
		}
		if got, want := n.answer.result(), strings.Join(final, "\n\n"); got != want {
			t.Fatalf("completion %q, want %q", got, want)
		}
		turn := LatestTurn(state)
		if turn["status"] != outcome {
			t.Fatalf("turn status %v, want %s", turn["status"], outcome)
		}
		for _, v := range arr(turn["timeline"]) {
			row := obj(v)
			if row["kind"] != "assistant" {
				continue
			}
			id := str(row["itemId"])
			status := "complete"
			if !confirmed[id] && outcome != "completed" {
				status = map[string]string{"interrupted": "cancelled", "failed": "failed"}[outcome]
			}
			if row["content"] != wantText[id] || row["status"] != status {
				t.Fatalf("message %s = %v, want %q (%s)", id, row, wantText[id], status)
			}
			delete(wantText, id)
		}
		if len(wantText) != 0 {
			t.Fatalf("missing timeline messages %v", wantText)
		}
	})
}
