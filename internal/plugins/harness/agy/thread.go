package agy

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
)

type permission struct {
	callID  string
	rpcID   json.RawMessage
	options map[string]string
}
type execution struct {
	tools          map[string]toolContext
	cancel         context.CancelCauseFunc
	done           chan struct{}
	settleErr      error
	client         *client
	promptWritten  chan struct{}
	stopReplyErr   error
	stopping       bool
	requests       map[string]permission
	sequence       int64
	lastTextCommit time.Time
	lastProgress   time.Time
	idle           *time.Timer
}
type handle struct {
	adapter              *Adapter
	open                 plugin.OpenContext
	mu                   sync.Mutex
	state                state
	active               *execution
	peer                 *client
	native               catalog
	closed               bool
	terminalWritePending bool
	peerCloseErr         error
	closeMu              sync.Mutex
}

func (a *Adapter) Open(ctx context.Context, in plugin.OpenContext) (plugin.Handle, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if i := in.Injection; i != nil && (i.Tools != nil || len(i.Seed)+len(i.Instructions)+len(i.ContextEntries) > 0) {
		return nil, errors.New("Antigravity does not support coordinator injection")
	}
	s, err := decodeState(in.SessionState.Read())
	if err != nil {
		return nil, err
	}
	h := &handle{state: s, adapter: a, open: in}
	// A fresh handle cannot answer requests belonging to a dead stdio peer.
	if n := len(s.Turns); n > 0 && !s.Turns[n-1].Terminal() {
		s.Turns[n-1].finish("interrupted", time.Now().UnixMilli())
		if err = h.commit(ctx); err != nil {
			return nil, err
		}
	}
	return h, nil
}
func (h *handle) commit(ctx context.Context) error {
	raw, err := json.Marshal(h.state)
	if err != nil {
		return err
	}
	return h.open.SessionState.Commit(ctx, raw)
}
func preparePrompt(req plugin.SendRequest) ([]object, string, error) {
	var prompt []object
	var visible []string
	for _, entry := range req.ContextEntries {
		prompt = append(prompt, object{"type": "text", "text": entry.Content})
	}
	if len(req.Input.Annotations) > 0 && string(req.Input.Annotations) != "null" {
		prompt = append(prompt, object{"type": "text", "text": string(req.Input.Annotations)})
	}
	for _, p := range req.Input.Parts {
		var text string
		switch p.Kind {
		case "text":
			text = p.Text
		case "mention", "skill":
			text = p.Name + " (" + p.Path + ")"
		case "local-file":
			if p.File == nil || p.File.Path == "" {
				return nil, "", errors.New("Antigravity requires a resolved attachment")
			}
			text = p.File.Path
		default:
			return nil, "", fmt.Errorf("Antigravity does not support %s input", p.Kind)
		}
		visible = append(visible, text)
		prompt = append(prompt, object{"type": "text", "text": text})
	}
	return prompt, strings.Join(visible, "\n"), nil
}
func (h *handle) Send(ctx context.Context, req plugin.SendRequest) (err error) {
	if req.FollowUpOnly {
		return plugin.ErrFollowUpUnavailable
	}
	prompt, text, err := preparePrompt(req)
	if err != nil {
		return err
	}
	record := h.open.ReadThread()
	s, err := parseSettings(record.Settings)
	if err != nil {
		return err
	}
	cwd := record.Cwd
	if record.Worktree != nil {
		cwd = record.Worktree.Cwd
	}
	h.mu.Lock()
	if h.closed {
		h.mu.Unlock()
		return errors.New("Antigravity thread is closed")
	}
	if h.active != nil {
		h.mu.Unlock()
		return errors.New("wait for the active Antigravity turn to finish before sending")
	}
	if err = errors.Join(h.peerCloseErr, h.retryTerminalLocked(ctx)); err != nil {
		h.mu.Unlock()
		return err
	}
	if t := h.state.find(req.ExecutionID); t != nil {
		ended := t.Terminal()
		h.mu.Unlock()
		if ended {
			return plugin.ErrExecutionEnded
		}
		return errors.New("Antigravity execution is already present")
	}
	runCtx, cancel := context.WithCancelCause(context.WithoutCancel(ctx))
	run := &execution{cancel: cancel, done: make(chan struct{}), requests: map[string]permission{}}
	h.active = run
	h.state.Turns = append(h.state.Turns, turn{PublicExecution: model.PublicExecution{ExecutionID: req.ExecutionID, Status: "running", StartedAt: time.Now().UnixMilli()}, Prompt: text, UserRowID: req.FollowUpRowID})
	sessionID := h.state.Session
	if err = h.commit(ctx); err != nil {
		h.state.Turns = h.state.Turns[:len(h.state.Turns)-1]
		h.active = nil
		h.mu.Unlock()
		cancel(nil)
		return err
	}
	h.mu.Unlock()
	// Core cancels the send context before calling Interrupt. Deliver the native
	// cancellation first and kill only this run if the peer stops responding.
	stopCaller := context.AfterFunc(ctx, func() { h.requestStop(run) })
	defer stopCaller()
	defer func() {
		h.mu.Lock()
		defer h.mu.Unlock()
		t := h.state.find(req.ExecutionID)
		status := "completed"
		if cause := context.Cause(runCtx); cause != nil {
			err = cause
		}
		if run.stopping || errors.Is(err, context.Canceled) {
			status = "interrupted"
		} else if err != nil {
			status = "failed"
			msg := excerpt(err.Error())
			t.Error = &msg
		}
		t.finish(status, time.Now().UnixMilli())
		commitErr := h.commit(context.WithoutCancel(ctx))
		h.terminalWritePending = commitErr != nil
		run.settleErr = errors.Join(run.stopReplyErr, h.peerCloseErr, commitErr)
		err = errors.Join(err, run.settleErr)
		h.active = nil
		cancel(nil)
		close(run.done)
	}()
	if req.Admitted != nil {
		if err = req.Admitted(); err != nil {
			return err
		}
	}
	// Send owns the native connection until its terminal commit. Close waits on
	// that commit before taking an idle peer.
	c, weight, err := h.acquirePeer(runCtx, cwd)
	if err != nil {
		return err
	}
	// A cancelled or failed peer drains before another startup can enter.
	defer func() { h.adapter.peers.Release(weight) }()
	abort := context.AfterFunc(runCtx, c.abort)
	defer func() {
		stopped := abort()
		h.mu.Lock()
		retire := run.stopping
		h.mu.Unlock()
		// A delayed cancellation write must never reach a successor prompt.
		if retire || err != nil || !stopped || runCtx.Err() != nil {
			_ = h.closePeer(c) // The terminal write forwards any retained drain failure to Stop.
			err = c.exitCause(err)
		}
	}()
	timer := time.AfterFunc(30*time.Second, func() { cancel(context.DeadlineExceeded) })
	defer timer.Stop()
	if h.native.ID == "" {
		info, initErr := c.initialize()
		if initErr != nil {
			return initErr
		}
		h.native, err = c.session(info, cwd, sessionID)
		if err != nil {
			return err
		}
	}
	if weight == coldStartWeight {
		// Keep one permit for this prompt as the initialized peer becomes shareable.
		h.adapter.peers.Release(coldStartWeight - 1)
		weight = 1
	}
	cat := &h.native
	if cat.Modes.Current != "default" {
		if err = c.call("session/set_mode", object{"sessionId": cat.ID, "modeId": "default"}, nil); err != nil {
			return err
		}
	}
	cat.Modes.Current = "default"
	if s.Model != "" && s.Model != cat.Models.Current {
		if !slices.ContainsFunc(cat.Models.Available, func(m nativeModel) bool { return m.ID == s.Model }) {
			return errors.New("selected Antigravity model is unavailable")
		}
		if err = c.call("session/set_model", object{"sessionId": cat.ID, "modelId": s.Model}, nil); err != nil {
			return err
		}
		cat.Models.Current = s.Model
	}
	timer.Stop()
	h.mu.Lock()
	h.state.Session = cat.ID
	h.state.find(req.ExecutionID).Model = cat.Models.Current
	run.client = c
	err = h.commit(runCtx)
	h.mu.Unlock()
	if err != nil {
		return err
	}
	watch := watchTrajectory(c.geminiDir, cat.ID)
	var result struct {
		Reason string `json:"stopReason"`
	}
	// Publish the prompt and its Stop target together. The reader can receive a
	// permission as soon as the write reaches the peer.
	h.mu.Lock()
	if run.stopping {
		h.mu.Unlock()
		return context.Canceled
	}
	written := make(chan struct{})
	run.promptWritten = written
	run.lastProgress = time.Now()
	h.mu.Unlock()
	// A terminal ACP result can precede the native recovery index's idle write.
	h.adapter.promptOwners.LoadOrStore(c, &nativePrompt{session: cat.ID})
	rpc, err := c.send("session/prompt", object{"sessionId": cat.ID, "prompt": prompt}, func(f frame) error { return h.event(runCtx, run, req.ExecutionID, cat.ID, f) })
	close(written)
	if err != nil {
		return err
	}
	h.watchPrompt(run)
	err = c.response(rpc, &result)
	h.mu.Lock()
	run.promptWritten = nil
	if run.idle != nil {
		run.idle.Stop()
	}
	h.mu.Unlock()
	if err != nil {
		if errors.Is(err, errACPClosed) && watch.failed() {
			return fmt.Errorf("Antigravity recorded a provider error: %w", err)
		}
		return err
	}
	switch result.Reason {
	case "end_turn":
		if watch.failed() {
			return errors.New("Antigravity recorded a provider error")
		}
	case "cancelled":
		h.mu.Lock()
		run.stopping = true
		h.mu.Unlock()
	default:
		return fmt.Errorf("Antigravity stopped (%s)", excerpt(result.Reason))
	}
	return nil
}

func (h *handle) acquirePeer(ctx context.Context, cwd string) (*client, int64, error) {
	if c := h.peer; c != nil {
		if err := h.adapter.peers.Acquire(ctx, 1); err != nil {
			return nil, 0, err
		}
		select {
		case <-c.done:
			// A retained peer may exit while this prompt waits behind a cold start.
			err := h.closePeer(c)
			h.adapter.peers.Release(1)
			if err != nil {
				return nil, 0, err
			}
		default:
			return c, 1, nil
		}
	}
	c, err := h.adapter.startPeer(ctx, cwd)
	if err != nil {
		return nil, 0, err
	}
	h.peer = c
	h.native = catalog{}
	return c, coldStartWeight, nil
}

// A silent native peer can keep its pipes open forever. An outstanding
// permission belongs to the user and has no inactivity deadline.
func (h *handle) watchPrompt(run *execution) {
	const timeout = 15 * time.Minute
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.active != run || run.promptWritten == nil || run.stopping {
		return
	}
	delay := time.Until(run.lastProgress.Add(timeout))
	if len(run.requests) > 0 {
		delay = timeout
	}
	if delay <= 0 {
		run.cancel(errors.New("Antigravity sent no prompt progress for 15 minutes"))
		return
	}
	run.idle = time.AfterFunc(delay, func() { h.watchPrompt(run) })
}

func (h *handle) requestStop(run *execution) {
	h.mu.Lock()
	if h.active != run || run.stopping {
		h.mu.Unlock()
		return
	}
	run.stopping = true
	if run.promptWritten == nil {
		run.cancel(context.Canceled)
		h.mu.Unlock()
		return
	}
	c, session := run.client, h.state.Session
	// Scope both the notification and the fallback to this one stdio process.
	timer := time.AfterFunc(time.Second, func() { run.cancel(context.Canceled) })
	defer timer.Stop()
	// A concurrent Stop must follow the prompt on the wire. Its abort timer
	// also bounds an unfinished prompt write to an unresponsive peer.
	<-run.promptWritten
	// Respond and terminal tool updates consume the same map under h.mu.
	// Write the outstanding replies first: a peer may exit on session/cancel.
	for id, p := range run.requests {
		if err := c.cancelPermission(p.rpcID); err != nil {
			run.stopReplyErr = fmt.Errorf("cancel Antigravity permission: %w", err)
			run.cancel(err)
			h.mu.Unlock()
			return
		}
		delete(run.requests, id)
	}
	if err := c.write(object{"method": "session/cancel", "params": object{"sessionId": session}}); err != nil {
		run.cancel(context.Canceled)
	}
	h.mu.Unlock()
	<-run.done
}

// A failed terminal write leaves the finished turn in memory. Retry that
// exact state before acknowledging an idle Stop or admitting another input.
func (h *handle) retryTerminalLocked(ctx context.Context) error {
	if !h.terminalWritePending {
		return nil
	}
	err := h.commit(ctx)
	h.terminalWritePending = err != nil
	return err
}

func (h *handle) stop(ctx context.Context, closing bool) error {
	h.mu.Lock()
	if closing {
		h.closed = true
	}
	run := h.active
	if run == nil {
		err := errors.Join(h.peerCloseErr, h.retryTerminalLocked(ctx))
		h.mu.Unlock()
		return err
	}
	h.mu.Unlock()
	go h.requestStop(run)
	select {
	case <-run.done:
		return run.settleErr
	case <-ctx.Done():
		run.cancel(ctx.Err())
		return ctx.Err()
	}
}
func (h *handle) Interrupt(ctx context.Context) error { return h.stop(ctx, false) }

// Send owns the peer while active. Close takes it only after Send settles.
// An uncertain group drain fences the peer and its process group ID.
func (h *handle) closePeer(c *client) error {
	err := h.adapter.retirePeer(c)
	h.mu.Lock()
	defer h.mu.Unlock()
	h.peerCloseErr = err
	if err == nil {
		h.peer = nil
	}
	return err
}

func (h *handle) Close() error {
	h.closeMu.Lock()
	defer h.closeMu.Unlock()
	stopErr := h.stop(context.Background(), true)
	h.mu.Lock()
	c := h.peer
	closeErr := h.peerCloseErr
	id := h.native.ID
	h.mu.Unlock()
	if c == nil || closeErr != nil {
		return stopErr
	}
	if c.canClose && id != "" {
		timeout := time.AfterFunc(2*time.Second, c.abort)
		_ = c.call("session/close", object{"sessionId": id}, nil)
		timeout.Stop()
	}
	return errors.Join(stopErr, h.closePeer(c))
}
func (h *handle) Read(context.Context, string) (string, error) {
	return "", errors.New("Antigravity does not provide independent history questions; open the saved thread to read its transcript")
}
