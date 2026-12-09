package opencode

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

// Cross the native durable event and persisted observation boundaries using
// the same visible error for each cause. Only the machine fields classify it.
func TestOpenCodeQuotaCooldownProperties(test *testing.T) {
	rapidcheck.Check(test, func(t *rapid.T) {
		state, err := DecodeState(nil)
		if err != nil {
			t.Fatal(err)
		}
		const root, child = "ses_root", "ses_child"
		state.NativeSessionID = root
		storage := &reviewSessionStore{}
		thread := &Thread{state: state, observed: map[string]bool{root: true, child: true}, open: plugin.OpenContext{SessionState: storage}}
		created := rapid.Int64Range(1_700_000_000_000, 1_900_000_000_000).Draw(t, "finished-at")
		delay := rapid.Int64Range(1, 90_000_000).Draw(t, "provider-delay-ms")
		invalid := rapid.SampledFrom([]any{nil, -1.0, 0.0, 1.5, "90000", float64(1 << 54)}).Draw(t, "invalid-delay")
		other := rapid.SampledFrom([]string{"provider.rate-limit", "provider.transport", "unknown"}).Draw(t, "other-cause")

		httpStatus := rapid.SampledFrom([]int{400, 401, 403, 408, 500, 503}).Draw(t, "non-429-status")
		resetSeconds := created/1000 + rapid.Int64Range(1, 604_800).Draw(t, "window-seconds")
		control := rapid.SampledFrom([]string{"http status", "native type", "body type", "invalid JSON", "unsafe timestamp"}).Draw(t, "subscription-control")
		branch := rapid.SampledFrom([]string{"stale", "different outcome", "superseded", "expired", "foreign export", "missing session outcome", "missing all outcomes"}).Draw(t, "snapshot-control")

		sendError := func(session string, failure Object, seq int) {
			t.Helper()
			raw, err := json.Marshal(Object{
				"type": "session.execution.failed", "created": created,
				"durable": Object{"aggregateID": session, "seq": seq},
				"data":    Object{"sessionID": session, "error": failure},
			})
			if err != nil {
				t.Fatal(err)
			}
			var event Event
			if err := json.Unmarshal(raw, &event); err != nil {
				t.Fatal(err)
			}
			if err := thread.acceptEvent(test.Context(), event, true); err != nil {
				t.Fatal(err)
			}
		}
		send := func(session, cause string, status int, hint any, seq int) {
			t.Helper()
			sendError(session, Object{"type": cause, "message": "free usage limit reached", "status": status, "retryAfterMs": hint}, seq)
		}
		project := func(committed *reviewSessionStore, id, status string, want int64) *model.PublicExecution {
			t.Helper()
			observation, err := (StateAdapter{}).Project(committed.Read())
			if err != nil {
				t.Fatal(err)
			}
			e := observation.LatestExecution
			if e == nil || e.ExecutionID != id || e.Status != status {
				t.Fatalf("committed execution = %+v, want %s %s", e, id, status)
			}
			raw, err := json.Marshal(e)
			if err != nil {
				t.Fatal(err)
			}
			rendered, err := (StateAdapter{}).ProjectRenderer(committed.Read(), model.RendererScope{Kind: "execution", Key: id})
			if err != nil {
				t.Fatal(err)
			}
			for _, view := range [][]byte{raw, rendered} {
				if bytes.Contains(view, []byte(`"retryAt":`)) || bytes.Contains(view, []byte(`"quotaRetryAt":`)) {
					t.Fatalf("private retry deadline leaked to the public execution or renderer for %s", id)
				}
			}
			var retryAt int64
			if source, ok := any(StateAdapter{}).(interface {
				BackgroundRetryAt(json.RawMessage) (int64, error)
			}); ok {
				retryAt, err = source.BackgroundRetryAt(committed.Read())
				if err != nil {
					t.Fatal(err)
				}
			}
			if retryAt != want {
				t.Fatalf("%s private retry deadline = %d, want %d", id, retryAt, want)
			}
			return e
		}

		if err := state.Begin("first", created-10); err != nil {
			t.Fatal(err)
		}
		send(child, "provider.free-limit", 429, delay, 1)
		project(storage, "first", "running", 0)
		send(root, "provider.free-limit", 429, delay, 1)
		project(storage, "first", "failed", created+delay)
		if err := state.Begin("second", created-3); err != nil {
			t.Fatal(err)
		}
		send(root, "provider.free-limit", 429, delay, 1) // Replay from the previous execution.
		send(root, other, 429, delay, 2)
		project(storage, "second", "failed", 0)
		if err := state.Begin("third", created-1); err != nil {
			t.Fatal(err)
		}
		send(root, "provider.free-limit", 429, invalid, 3)
		project(storage, "third", "failed", 0)
		if err := state.Begin("other-status", created-1); err != nil {
			t.Fatal(err)
		}
		send(root, "provider.free-limit", httpStatus, delay, 4)
		project(storage, "other-status", "failed", 0)

		subscriptionFailure := func(reset int64) Object {
			body := fmt.Sprintf(`{"error":{"type":"usage_limit_reached","resets_at":%d}}`, reset)
			return Object{"type": "provider.quota", "status": 429, "response": Object{"body": body}}
		}
		if err := state.Begin("subscription", created-1); err != nil {
			t.Fatal(err)
		}
		sendError(root, subscriptionFailure(resetSeconds), 5)
		project(storage, "subscription", "failed", resetSeconds*1000)
		if err := state.Begin("unrelated-response", created-1); err != nil {
			t.Fatal(err)
		}
		conflict := subscriptionFailure(resetSeconds)
		switch control {
		case "http status":
			conflict["status"] = httpStatus
		case "native type":
			conflict["type"] = other
		case "body type":
			conflict["response"] = Object{"body": fmt.Sprintf(`{"error":{"type":"insufficient_quota","resets_at":%d}}`, resetSeconds)}
		case "invalid JSON":
			conflict["response"] = Object{"body": "usage limit reached"}
		case "unsafe timestamp":
			conflict = subscriptionFailure(model.MaximumSafeInteger/1000 + 1)
		}
		sendError(root, conflict, 6)
		project(storage, "unrelated-response", "failed", 0)

		// A registered child can settle its automatic execution; its provider
		// deadline belongs to that child, not to the root configuration.
		if err := state.Begin("automatic", created-1); err != nil {
			t.Fatal(err)
		}
		state.AutomaticExecutions["automatic"] = []string{child}
		state.NativeExecutions[child] = "automatic"
		send(child, "provider.free-limit", 429, delay, 2)
		project(storage, "automatic", "failed", 0)

		// A restart can export a newer idle record than the durable SSE cursor.
		// The absolute deadline comes from the original native completion time.
		idle := time.Now().UnixMilli() - 2_000
		hint := 60_000 + delay
		checkRecovery := func(mode string, startup bool) {
			t.Helper()
			const session = "ses_snapshot"
			scenario, err := DecodeState(nil)
			if err != nil {
				t.Fatal(err)
			}
			scenario.NativeSessionID = session
			if err := scenario.Begin("recovery", idle-1_000); err != nil {
				t.Fatal(err)
			}
			store := &reviewSessionStore{}
			record := Object{"id": "idle_1", "type": "idle", "outcome": "failed", "time": Object{"created": idle},
				"error": Object{"type": "provider.free-limit", "status": 429, "retryAfterMs": hint}}
			messages := []Object{record}
			owner := session
			info := Object{"id": session, "outcome": "failed", "time": Object{"idle": idle}}
			switch mode {
			case "subscription":
				record["error"] = subscriptionFailure(resetSeconds)
			case "stale":
				record["time"] = Object{"created": idle - 1}
			case "different outcome":
				record["outcome"] = "interrupted"
			case "superseded":
				messages = append(messages, Object{"id": "idle_2", "type": "idle", "outcome": "succeeded", "time": Object{"created": idle + 1}})
			case "expired":
				record["error"].(Object)["retryAfterMs"] = 1
			case "missing session outcome":
				delete(info, "outcome")
			case "missing all outcomes":
				delete(info, "outcome")
				messages = []Object{}
			case "foreign export":
				owner = "ses_other"
			}
			native := &Runtime{ctx: test.Context(), URL: "http://native", bridge: &Bridge{current: map[string]*registration{session: {}}}}
			native.client = &http.Client{Transport: quotaTransport(func(req *http.Request) (*http.Response, error) {
				switch req.URL.Path {
				case "/api/session", "/api/session/active":
					return quotaReply(200, Object{})
				case "/api/shell", sessionPath(session, "/form"), sessionPath(session, "/permission"):
					return quotaReply(200, []Object{})
				case "/api/experimental/session/" + session + "/log":
					return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader("data: {\"type\":\"log.synced\"}\n\n"))}, nil
				case "/api/experimental/session/" + session + "/export":
					return quotaReply(200, Object{"info": Object{"id": owner}, "messages": messages})
				case sessionPath(session, ""):
					return quotaReply(200, info)
				default:
					return nil, fmt.Errorf("unexpected native request %s", req.URL.Path)
				}
			})}
			recovery := &Thread{state: scenario, native: native, observed: map[string]bool{}, open: plugin.OpenContext{SessionState: store}}
			err = recovery.reconcile(test.Context(), startup)
			if mode == "foreign export" {
				if err == nil || len(store.Read()) != 0 {
					t.Fatal("foreign export admitted")
				}
				return
			}
			if err != nil {
				t.Fatal(err)
			}
			expected := int64(0)
			status := "failed"
			switch mode {
			case "missing all outcomes":
				status = "running"
				if startup {
					status = "interrupted"
				}
			case "matched", "missing session outcome":
				expected = idle + hint
			case "subscription":
				expected = resetSeconds * 1000
			case "expired":
				expected = idle + 1 // A later reopen must not move a past provider deadline forward.
			}
			settled := project(store, "recovery", status, expected)
			if expected != 0 && (settled.FinishedAt == nil || *settled.FinishedAt != idle) {
				t.Fatalf("recovered end time = %v, want native idle %d", settled.FinishedAt, idle)
			}
		}
		for _, mode := range []string{"matched", "subscription", branch} {
			checkRecovery(mode, false)
			checkRecovery(mode, true)
		}
	})
}
