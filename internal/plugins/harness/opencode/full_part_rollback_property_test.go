package opencode

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"testing"
	"testing/synctest"
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

func TestOpenCodeFullPartRollbackProperties(test *testing.T) {
	rapidcheck.Check(test, func(t *rapid.T) {
		source := rapid.SampledFrom([]string{"export", "end"}).Draw(t, "full body source")
		rollback := rapid.Bool().Draw(t, "reject full body write")
		rewrite := rapid.Bool().Draw(t, "replace confirmed prefix")
		seenTail := rapid.Bool().Draw(t, "receive tail before recovery")
		kind := rapid.SampledFrom([]string{"text", "reasoning"}).Draw(t, "part")
		prefix := rapid.SampledFrom([]string{"A", "界", "🙂"}).Draw(t, "confirmed prefix")
		tail := rapid.SampledFrom([]string{"B", "文", "🙂", prefix}).Draw(t, "remaining chunk")
		var err error
		synctest.Test(test, func(*testing.T) {
			err = observeFullPartRollback(source, rollback, rewrite, seenTail, kind, prefix, tail)
		})
		if err != nil {
			t.Fatal(err)
		}
	})
}

func observeFullPartRollback(source string, rollback, rewrite, seenTail bool, kind, prefix, tail string) error {
	const root, msg, execution = "native-root", "previous-step", "live-execution"
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	state, err := DecodeState(nil)
	if err != nil {
		return err
	}
	if err = state.Begin(execution, 1); err != nil {
		return err
	}
	state.NativeSessionID = root
	state.NativeExecutions[root] = execution
	store := &reconnectStore{}
	reg := &registration{}
	bridge := &Bridge{current: map[string]*registration{root: reg}, versions: map[string]*registration{root + ":1": reg}, parents: map[string]string{}}
	peer := &Runtime{ctx: ctx, URL: "http://peer", bridge: bridge}
	thread := &Thread{state: state, native: peer, life: ctx, observed: map[string]bool{root: true}, busy: map[string]bool{root: true},
		eventQueue: make(chan queuedEvent, 8), workerDone: make(chan struct{}), open: plugin.OpenContext{SessionState: store, ReadThread: func() model.SessionRecord { return model.SessionRecord{} }}}
	reg.config = thread.bridge(nil)
	go thread.events()
	defer func() { cancel(); <-thread.workerDone }()
	send := func(id, text string) error {
		e := Event{ID: id, Type: "session." + kind + ".delta", Data: Object{"sessionID": root, "assistantMessageID": msg, "ordinal": 0, "delta": text}}
		err := thread.queueEvent(peer, e)
		synctest.Wait()
		return err
	}
	stored := func() (string, error) {
		s, e := DecodeState(store.Read())
		if e != nil {
			return "", e
		}
		m := s.message("assistant", msg, root)
		if m == nil || m.ExecutionID != execution || len(m.Parts) != 1 || m.Parts[0].Type != kind {
			return "", fmt.Errorf("unexpected stored message: %+v", m)
		}
		return m.Parts[0].Text, nil
	}
	if err := send("first", prefix); err != nil {
		return err
	}
	time.Sleep(100 * time.Millisecond)
	synctest.Wait()
	if got, err := stored(); err != nil || got != prefix {
		return fmt.Errorf("normal coalesced prefix checkpoint got %q: %v", got, err)
	}
	if seenTail {
		if err := send("second", tail); err != nil {
			return err
		}
	}
	full := prefix + tail
	authoritative := full
	if rewrite {
		authoritative = "!" + tail
	}
	peer.client = &http.Client{Transport: quotaTransport(func(r *http.Request) (*http.Response, error) {
		switch r.URL.Path {
		case "/api/session":
			return quotaReply(200, Object{"data": []Object{}})
		case "/api/session/active":
			return quotaReply(200, Object{root: Object{}})
		case "/api/shell", sessionPath(root, "/form"):
			return quotaReply(200, []Object{})
		case "/api/experimental/session/" + root + "/log":
			if err := send("first", prefix); err != nil {
				return nil, err
			}
			var log strings.Builder
			if source == "end" {
				e := Object{"type": "session." + kind + ".ended", "id": "full", "created": 2, "data": Object{"sessionID": root, "assistantMessageID": msg, "ordinal": 0, "text": authoritative}}
				raw, err := json.Marshal(e)
				if err != nil {
					return nil, err
				}
				fmt.Fprintf(&log, "data: %s\n\n", raw)
			}
			log.WriteString("data: {\"type\":\"log.synced\"}\n\n")
			return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(log.String()))}, nil
		case "/api/experimental/session/" + root + "/export":
			rows := []Object{}
			if source == "export" {
				rows = []Object{{"type": "assistant", "id": msg, "time": Object{"created": 1, "completed": 2}, "content": []Object{{"type": kind, "text": authoritative}}}}
			}
			return quotaReply(200, Object{"info": Object{"id": root}, "messages": rows})
		case sessionPath(root, "/permission"):
			writeError := errors.New("fixture rejected the full body")
			expectedCode := http.StatusOK
			if rollback {
				store.writeError = writeError
				expectedCode = http.StatusForbidden
			}
			_, code, err := bridge.invoke(ctx, "/before-model", Object{
				"sessionID": root, "rootSessionID": root, "revision": 1, "kind": "compaction",
				"model": Object{"providerID": "p", "id": "m"},
			})
			store.writeError = nil
			if code != expectedCode || (rollback && !errors.Is(err, writeError)) || (!rollback && err != nil) {
				return nil, fmt.Errorf("model hook commit got %d %v, want status %d", code, err, expectedCode)
			}
			expectedBody := authoritative
			if rollback {
				expectedBody = prefix
			}
			if got, err := stored(); err != nil || got != expectedBody {
				return nil, fmt.Errorf("model hook write stored %q, want %q: %v", got, expectedBody, err)
			}
			return quotaReply(200, []Object{})
		default:
			return nil, fmt.Errorf("unexpected %s", r.URL.Path)
		}
	})}
	if err := thread.reconcile(ctx, false); err != nil {
		return err
	}
	if err := send("second", tail); err != nil {
		return err
	}
	time.Sleep(100 * time.Millisecond)
	synctest.Wait()
	got, err := stored()
	if err != nil {
		return err
	}
	want := authoritative
	if rollback {
		want = full
	}
	if got != want {
		return fmt.Errorf("%s, rollback=%t: committed %q, want %q", source, rollback, got, want)
	}
	return nil
}
