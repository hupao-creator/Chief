package opencode

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strings"
	"testing"
	"testing/synctest"
	"time"

	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

func TestOpenCodeReconnectTextProperties(test *testing.T) {
	rapidcheck.Check(test, func(t *rapid.T) {
		kind := rapid.SampledFrom([]string{"text", "reasoning"}).Draw(t, "part")
		middle := rapid.SliceOfN(rapid.SampledFrom([]string{"B", "界", "🙂"}), 0, 4).Draw(t, "chunks during export")
		var err error
		synctest.Test(test, func(*testing.T) {
			err = observeReconnectText(kind, middle)
			if err == nil && len(middle) > 0 {
				err = observeReconnectTextAfterAdmission(kind, middle[0])
			}
		})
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

type reconnectAdmission struct{ state *reviewSessionStore }

func (a reconnectAdmission) Accept(ctx context.Context, project func(string) (json.RawMessage, error)) (string, error) {
	data, err := project("automatic")
	if err != nil {
		return "", err
	}
	return "automatic", a.state.Commit(ctx, data)
}

func observeReconnectTextAfterAdmission(kind, chunk string) error {
	const root, settled, open, owner = "root", "settled-message", "open-message", "original"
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
	store := &reviewSessionStore{}
	native := &Runtime{ctx: ctx, URL: "http://peer", bridge: &Bridge{current: map[string]*registration{root: {}}}}
	thread := &Thread{state: state, native: native, life: ctx, observed: map[string]bool{root: true}, busy: map[string]bool{root: true}, eventQueue: make(chan queuedEvent, 8), workerDone: make(chan struct{}), open: plugin.OpenContext{SessionState: store, ExecutionAdmission: reconnectAdmission{store}}}
	go thread.events()
	defer func() { cancel(); <-thread.workerDone }()
	send := func(message, id, text string) error {
		err := thread.queueEvent(native, Event{ID: id, Type: "session." + kind + ".delta", Data: Object{"sessionID": root, "assistantMessageID": message, "ordinal": 0, "delta": text}})
		synctest.Wait()
		return err
	}
	for _, message := range []string{settled, open} {
		if err = send(message, "first", "A"); err != nil {
			return err
		}
	}

	native.client = &http.Client{Transport: quotaTransport(func(r *http.Request) (*http.Response, error) {
		switch r.URL.Path {
		case "/api/session":
			return quotaReply(200, Object{"data": []Object{}})
		case "/api/experimental/session/" + root + "/log":
			// This live chunk is buffered while reconciliation reads the log.
			for _, delta := range []struct{ message, id, text string }{
				{settled, "last", chunk}, {open, "first", "A"}, {open, "last", chunk},
			} {
				if err := send(delta.message, delta.id, delta.text); err != nil {
					return nil, err
				}
			}
			ended := Object{"type": "session.execution.succeeded", "data": Object{"sessionID": root}, "id": "end", "created": 3, "durable": Object{"aggregateID": root, "seq": 1}}
			raw, err := json.Marshal(ended)
			if err != nil {
				return nil, err
			}
			body := "data: " + string(raw) + "\n\ndata: {\"type\":\"log.synced\"}\n\n"
			return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(body))}, nil
		case "/api/experimental/session/" + root + "/export":
			row := Object{"type": "assistant", "id": settled, "time": Object{"created": 1, "completed": 2}, "content": []Object{{"type": kind, "text": "A" + chunk}}}
			return quotaReply(200, Object{"info": Object{"id": root}, "messages": []Object{row}})
		case "/api/session/active":
			return quotaReply(200, Object{})
		case "/api/shell", sessionPath(root, "/permission"):
			return quotaReply(200, []Object{})
		case sessionPath(root, "/form"):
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
	if active := durable.Active(); active == nil || active.ExecutionID != "automatic" || len(active.Interactions) != 1 {
		return fmt.Errorf("automatic form was not admitted")
	}
	for _, message := range []string{settled, open} {
		m := durable.message("assistant", message, root)
		if m == nil || m.ExecutionID != owner || len(m.Parts) != 1 || m.Parts[0].Type != kind {
			return fmt.Errorf("prior %s lost its ownership or part: %+v", message, m)
		}
		if got, want := m.Parts[0].Text, "A"+chunk; got != want {
			return fmt.Errorf("%s %s after automatic admission: persisted %q, want %q", message, kind, got, want)
		}
	}
	return nil
}
