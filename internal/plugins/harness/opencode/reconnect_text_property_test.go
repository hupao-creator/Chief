package opencode

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"slices"
	"strings"
	"testing"
	"testing/synctest"
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

func TestOpenCodeReconnectTextProperties(test *testing.T) {
	rapidcheck.Check(test, func(t *rapid.T) {
		kind := rapid.SampledFrom([]string{"text", "reasoning"}).Draw(t, "part")
		middle := rapid.SliceOfN(rapid.SampledFrom([]string{"B", "界", "🙂"}), 0, 4).Draw(t, "chunks during export")
		var err error
		synctest.Test(test, func(*testing.T) { err = observeReconnectText(kind, middle) })
		if err != nil {
			t.Fatal(err)
		}
	})
}

func observeReconnectText(kind string, middle []string) error {
	const root, message, execution = "ses_root", "msg_stream", "exec"
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	state, err := DecodeState(nil)
	if err != nil {
		return err
	}
	state.NativeSessionID = root
	if err := state.Begin(execution, 1); err != nil {
		return err
	}
	state.NativeExecutions[root] = execution
	store := &reviewSessionStore{}
	peer := &Runtime{ctx: ctx, URL: "http://peer", bridge: &Bridge{current: map[string]*registration{root: {}}}}
	thread := &Thread{state: state, life: ctx, native: peer, observed: map[string]bool{root: true}, busy: map[string]bool{root: true},
		open: plugin.OpenContext{SessionState: store}, eventQueue: make(chan queuedEvent, 8), workerDone: make(chan struct{})}
	go thread.events()
	defer func() { cancel(); <-thread.workerDone }()
	frame := func(msg, suffix, id, value string, ordinal int) Event {
		data := Object{"sessionID": root, "assistantMessageID": msg, "ordinal": ordinal}
		if suffix == "ended" {
			data["text"] = value
		} else if suffix == "delta" {
			data["delta"] = value
		}
		return Event{Type: "session." + kind + "." + suffix, ID: id, Data: data}
	}
	send := func(event Event) error {
		err := thread.queueEvent(peer, event)
		synctest.Wait()
		return err
	}
	deliver := func(chunk string) error {
		return send(frame(message, "delta", "", chunk, 0))
	}
	// Keep the one-chunk corpus trace. Longer bursts also overlap native
	// replay and a settled export with identifiable live events.
	overlap := len(middle) > 1
	peer.client = &http.Client{Transport: quotaTransport(func(req *http.Request) (*http.Response, error) {
		switch req.URL.Path {
		case "/api/session":
			return quotaReply(200, Object{"data": []Object{}})
		case "/api/session/active":
			return quotaReply(200, Object{root: Object{}})
		case "/api/shell", sessionPath(root, "/form"), sessionPath(root, "/permission"):
			return quotaReply(200, []Object{})
		case "/api/experimental/session/" + root + "/log":
			log := "data: {\"type\":\"log.synced\"}\n\n"
			if overlap {
				ended := frame("from-log", "ended", "ended", "full log", 0)
				raw, err := json.Marshal(ended)
				if err != nil {
					return nil, err
				}
				log = "data: " + string(raw) + "\n\n" + log
			}
			return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(log))}, nil
		case "/api/experimental/session/" + root + "/export":
			for _, chunk := range middle {
				if err := deliver(chunk); err != nil {
					return nil, err
				}
			}
			if overlap {
				for _, event := range []Event{
					frame("from-log", "delta", "old-log", "old", 0),
					frame("from-log", "delta", "new", middle[0], 1),
					frame("from-log", "started", "", "", 1),
					frame("from-log", "delta", "new", middle[0], 1),
					frame("from-log", "delta", "different", middle[0], 1),
					frame("from-export", "delta", "old-export", "old", 0),
				} {
					if err := send(event); err != nil {
						return nil, err
					}
				}
				exported := Object{"type": "assistant", "id": "from-export", "time": Object{"completed": 2},
					"content": []Object{{"type": kind, "text": "full export"}}}
				return quotaReply(200, Object{"info": Object{"id": root}, "messages": []Object{exported}})
			}
			// OpenCode exports settled messages. This assistant block is still open.
			return quotaReply(200, Object{"info": Object{"id": root}, "messages": []Object{}})
		default:
			return nil, fmt.Errorf("unexpected request %s", req.URL.Path)
		}
	})}
	if err := deliver("A"); err != nil {
		return err
	}
	if err := thread.reconcile(ctx, false); err != nil {
		return err
	}
	if err := deliver("C"); err != nil {
		return err
	}
	if overlap {
		if err := send(frame("from-log", "delta", "different", middle[0], 1)); err != nil {
			return err
		}
	}
	// Let the ordinary coalesced commit publish the open block before any
	// full-value ended frame can mask missing deltas.
	time.Sleep(time.Second)
	synctest.Wait()
	saved, err := DecodeState(store.Read())
	if err != nil {
		return err
	}
	m := saved.message("assistant", message, root)
	if m == nil || m.ExecutionID != execution || len(m.Parts) != 1 || m.Parts[0].Type != kind {
		return fmt.Errorf("unexpected committed message %+v", m)
	}
	if want := "A" + strings.Join(middle, "") + "C"; m.Parts[0].Text != want {
		return fmt.Errorf("committed %s %q, want received chunks %q", kind, m.Parts[0].Text, want)
	}
	if overlap {
		log := saved.message("assistant", "from-log", root)
		exported := saved.message("assistant", "from-export", root)
		if log == nil || len(log.Parts) != 2 || log.Parts[0].Text != "full log" || log.Parts[1].Text != middle[0]+middle[0] {
			return fmt.Errorf("replayed part or contiguous identical chunks changed: %+v", log)
		}
		if exported == nil || len(exported.Parts) != 1 || exported.Parts[0].Text != "full export" {
			return fmt.Errorf("buffered chunk changed settled export: %+v", exported)
		}
	}
	return nil
}

func TestOpenCodeReconnectAdmissionProperties(test *testing.T) {
	rapidcheck.Check(test, func(t *rapid.T) {
		scenario := rapid.SampledFrom([]string{"reject then form", "form only", "reject only", "model then form", "changed read then form", "commit rollback then form"}).Draw(t, "admission order")
		kind := rapid.SampledFrom([]string{"text", "reasoning"}).Draw(t, "part")
		chunk := rapid.SampledFrom([]string{"B", "界", "🙂"}).Draw(t, "chunk")
		var err error
		synctest.Test(test, func(*testing.T) { err = observeReconnectAdmission(scenario, kind, chunk) })
		if err != nil {
			t.Fatal(err)
		}
	})
}

type reconnectStore struct {
	reviewSessionStore
	writeError error
}

func (s *reconnectStore) Commit(ctx context.Context, data json.RawMessage) error {
	if s.writeError != nil {
		return s.writeError
	}
	return s.reviewSessionStore.Commit(ctx, data)
}

type reconnectAdmission struct {
	state  *reconnectStore
	reject func(context.Context) error
}

func (a *reconnectAdmission) Accept(ctx context.Context, project func(string) (json.RawMessage, error)) (string, error) {
	if a.reject != nil {
		return "", a.reject(ctx)
	}
	data, err := project("automatic")
	if err != nil {
		return "", err
	}
	return "automatic", a.state.Commit(ctx, data)
}

func observeReconnectAdmission(scenario, kind, chunk string) error {
	const root, settled, open, successor, owner = "root", "settled-message", "open-message", "successor-message", "original"
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	state, err := DecodeState(nil)
	if err != nil {
		return err
	}
	if err = state.Begin(owner, 1); err != nil {
		return err
	}
	state.NativeSessionID = root
	state.NativeExecutions[root] = owner
	store := &reconnectStore{}
	admission := &reconnectAdmission{state: store}
	reg := &registration{}
	bridge := &Bridge{current: map[string]*registration{root: reg}, versions: map[string]*registration{root + ":1": reg}, parents: map[string]string{}}
	native := &Runtime{ctx: ctx, URL: "http://peer", bridge: bridge}
	thread := &Thread{state: state, native: native, life: ctx, observed: map[string]bool{root: true}, busy: map[string]bool{root: true}, eventQueue: make(chan queuedEvent, 8), workerDone: make(chan struct{}),
		open: plugin.OpenContext{SessionState: store, ExecutionAdmission: admission, ReadThread: func() model.SessionRecord { return model.SessionRecord{} }}}
	reg.config = thread.bridge(nil)
	go thread.events()
	defer func() { cancel(); <-thread.workerDone }()
	type delta struct {
		message, id, text string
		ordinal           int
	}
	deliver := func(deltas ...delta) error {
		for _, d := range deltas {
			if err := thread.queueEvent(native, Event{ID: d.id, Type: "session." + kind + ".delta", Data: Object{
				"sessionID": root, "assistantMessageID": d.message, "ordinal": d.ordinal, "delta": d.text,
			}}); err != nil {
				return err
			}
			synctest.Wait()
		}
		return nil
	}
	if err = deliver(delta{settled, "first", "A", 0}, delta{open, "first", "A", 0}, delta{open, "first", "A", 1}); err != nil {
		return err
	}
	exported := "A" + chunk
	switch scenario {
	case "reject then form", "changed read then form", "commit rollback then form":
		if err = deliver(delta{settled, "last", chunk, 0}); err != nil {
			return err
		}
	default:
		// Only the authoritative export can restore this portion.
		exported += "!"
	}
	if scenario == "changed read then form" {
		if err = deliver(delta{open, "last", chunk, 0}); err != nil {
			return err
		}
	}

	native.client = &http.Client{Transport: quotaTransport(func(r *http.Request) (*http.Response, error) {
		switch r.URL.Path {
		case "/api/session":
			return quotaReply(200, Object{"data": []Object{}})
		case "/api/experimental/session/" + root + "/log":
			if err := deliver(delta{settled, "last", chunk, 0},
				delta{open, "first", "A", 0}, delta{open, "last", chunk, 0},
				delta{open, "first", "A", 1}, delta{open, "last", chunk, 1}); err != nil {
				return nil, err
			}
			ended := Object{"type": "session.execution.succeeded", "data": Object{"sessionID": root}, "id": "end", "created": 3, "durable": Object{"aggregateID": root, "seq": 1}}
			raw, err := json.Marshal(ended)
			if err != nil {
				return nil, err
			}
			body := "data: " + string(raw) + "\n\ndata: {\"type\":\"log.synced\"}\n\n"
			return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(body))}, nil
		case "/api/experimental/session/" + root + "/export":
			row := Object{"type": "assistant", "id": settled, "time": Object{"created": 1, "completed": 2}, "content": []Object{{"type": kind, "text": exported}}}
			return quotaReply(200, Object{"info": Object{"id": root}, "messages": []Object{row}})
		case "/api/session/active":
			return quotaReply(200, Object{})
		case "/api/shell":
			return quotaReply(200, []Object{})
		case sessionPath(root, "/permission"):
			switch scenario {
			case "form only":
				return quotaReply(200, []Object{})
			case "commit rollback then form":
				writeError := errors.New("fixture rejected snapshot commit")
				thread.mu.Lock()
				store.writeError = writeError
				err := thread.commitLocked(ctx)
				store.writeError = nil
				thread.mu.Unlock()
				if !errors.Is(err, writeError) {
					return nil, fmt.Errorf("commit rollback did not return the write error: %v", err)
				}
				return quotaReply(200, []Object{})
			}
			rejection := errors.New("fixture admission rejected")
			expectedCode := http.StatusOK
			if scenario != "model then form" {
				expectedCode = http.StatusForbidden
				admission.reject = func(ctx context.Context) error {
					if scenario == "changed read then form" {
						snapshot, err := DecodeState(store.Read())
						if err != nil {
							return err
						}
						parts := snapshot.message("assistant", open, root).Parts
						// Roll back one body and reorder the retained parts in the readback.
						parts[0].Text = "A"
						slices.Reverse(parts)
						if err := store.Commit(ctx, snapshot.Encode()); err != nil {
							return err
						}
					}
					return rejection
				}
			}
			_, code, hookErr := bridge.invoke(ctx, "/before-model", Object{
				"sessionID": root, "rootSessionID": root, "revision": 1, "kind": "compaction",
				"model": Object{"providerID": "p", "id": "m"},
			})
			admission.reject = nil
			if code != expectedCode || (expectedCode == http.StatusOK && hookErr != nil) ||
				(expectedCode == http.StatusForbidden && !errors.Is(hookErr, rejection)) {
				return nil, fmt.Errorf("model admission %s: got %d %v, want status %d", scenario, code, hookErr, expectedCode)
			}
			return quotaReply(200, []Object{})
		case sessionPath(root, "/form"):
			if scenario == "reject only" {
				return quotaReply(200, []Object{})
			}
			// The prior execution has seen this ID on two parts. A new message
			// in the successor must still accept it.
			if err := deliver(delta{successor, "first", chunk, 0}); err != nil {
				return nil, err
			}
			form := Object{"id": "new-form", "sessionID": root, "title": "Input", "fields": []any{Object{"key": "note", "type": "string"}}}
			return quotaReply(200, []Object{form})
		default:
			return nil, fmt.Errorf("unexpected URL %s", r.URL.Path)
		}
	})}
	if err = thread.reconcile(ctx, false); err != nil {
		return err
	}
	durable, err := DecodeState(store.Read())
	if err != nil {
		return err
	}
	if m := durable.message("assistant", settled, root); m == nil || m.ExecutionID != owner ||
		len(m.Parts) != 1 || m.Parts[0].Type != kind || m.Parts[0].Text != exported {
		return fmt.Errorf("%s changed settled %s, want %q: %+v", scenario, kind, exported, m)
	}
	m := durable.message("assistant", open, root)
	if m == nil || m.ExecutionID != owner || len(m.Parts) != 2 {
		return fmt.Errorf("%s lost open message: %+v", scenario, m)
	}
	for ordinal := range 2 {
		if p := m.findPart(kind, ordinal); p == nil || p.Text != "A"+chunk {
			return fmt.Errorf("%s changed open %s ordinal %d, want %q: %+v", scenario, kind, ordinal, "A"+chunk, p)
		}
	}
	active := durable.Active()
	if scenario == "reject only" {
		if active != nil {
			return fmt.Errorf("rejected model unexpectedly admitted: %+v", active)
		}
		return nil
	}
	if active == nil || active.ExecutionID != "automatic" || len(active.Interactions) != 1 {
		return fmt.Errorf("%s did not retain the form on its successor", scenario)
	}
	if m := durable.message("assistant", successor, root); m == nil || m.ExecutionID != active.ExecutionID ||
		len(m.Parts) != 1 || m.Parts[0].Type != kind || m.Parts[0].Text != chunk {
		return fmt.Errorf("%s changed successor %s, want %q: %+v", scenario, kind, chunk, m)
	}
	return nil
}
