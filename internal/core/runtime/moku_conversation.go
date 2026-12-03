package runtime

import (
	"context"
	"encoding/json"
	"errors"
	"slices"
	"strconv"
	"strings"

	"github.com/hupao-creator/Chief/internal/core/model"
)

type conversationMessage struct {
	ID             string                  `json:"id"`
	Role           string                  `json:"role"`
	CreatedAt      int64                   `json:"createdAt"`
	Text           string                  `json:"text"`
	Attachments    []string                `json:"attachments,omitempty"`
	FailureCode    string                  `json:"failureCode,omitempty"`
	ResendState    string                  `json:"resendState,omitempty"`
	ThreadID       string                  `json:"threadId,omitempty"`
	FailureID      string                  `json:"failureId,omitempty"`
	TargetReceipts []model.ChiefToolTarget `json:"targetReceipts,omitempty"`
	Dispatch       *conversationDispatch   `json:"dispatch,omitempty"`
}

type conversationDispatch struct {
	Target          map[string]any `json:"target"`
	Status          string         `json:"status,omitempty"`
	Pending         bool           `json:"pending,omitempty"`
	StartedThreadID string         `json:"startedThreadId,omitempty"`
}

// Project only explicit public coordinator rows. Harness turns and diagnostic
// strings may contain injected context or credentials.
func dialogueMessage(thread *model.ThreadRecord, raw json.RawMessage) (conversationMessage, bool) {
	var row struct {
		ID, Type, Role, Status, Content, Name, ExecutionID, Presentation string
		FailureCode, ResendState                                         string
		SystemEvent, IsError, Interrupted                                bool
		TargetReceipts                                                   []model.ChiefToolTarget
		CreatedAt, CompletedAt                                           int64
		Arguments                                                        struct {
			Text   string
			Target any
		}
		Result struct {
			OK              bool
			ThreadID, Error string
		}
		Attachments []struct{ Name string }
	}
	if json.Unmarshal(raw, &row) != nil || row.ID == "" || row.CreatedAt <= 0 || row.SystemEvent ||
		(row.Presentation != "" && row.Presentation != "visible") {
		return conversationMessage{}, false
	}
	if row.Type == "tool-operation" && (row.Name == "send_to_thread" || row.Name == "create_thread") &&
		len(row.TargetReceipts) == 0 && row.CompletedAt > 0 && (!row.IsError || row.Interrupted || model.LegacyChiefToolInterruption(row.Result.Error)) {
		row.TargetReceipts = model.LegacyChiefToolTargets(raw)
	}
	owner := thread.ID
	m := conversationMessage{ID: owner + "/" + row.ID, CreatedAt: row.CreatedAt}
	switch {
	case row.Type == "message" && row.Role == "user" && row.Status == "complete":
		m.Role, m.Text = "user", row.Content
		for _, file := range row.Attachments {
			if file.Name != "" {
				m.Attachments = append(m.Attachments, file.Name)
			}
		}
		return m, strings.TrimSpace(m.Text) != "" || len(m.Attachments) > 0
	case row.Type == "chief-failure":
		m.Role, m.ThreadID, m.FailureID = "chief", owner, row.ID
		m.FailureCode, m.ResendState = row.FailureCode, row.ResendState
		switch m.FailureCode {
		case "authentication":
			m.Text = "The model service rejected authentication. Check the host account or API key, then resend."
		case "rate-limit":
			m.Text = "The model service reached its request limit. Wait a moment, then resend."
		case "connection":
			m.Text = "Chief lost its connection and could not reconnect."
		case "startup":
			m.Text = "Chief could not open its host session. Check the host in Settings."
		case "host":
			m.Text = "Chief could not start. Choose an available host or model in Settings."
		case "execution":
			m.Text = "Chief stopped before it could finish the request."
		default:
			return conversationMessage{}, false
		}
		return m, true
	case row.Type == "tool-operation" && row.Name == "create_thread" && row.ExecutionID != "":
		target := auditTargetPreview(row.Arguments.Target)
		if target == nil {
			return conversationMessage{}, false
		}
		dispatch := &conversationDispatch{Target: target}
		m.Role, m.Text, m.Dispatch = "chief", "Dispatch failed", dispatch
		m.TargetReceipts = row.TargetReceipts
		execution := thread.Observation.LatestExecution
		active := row.CompletedAt == 0 && thread.Moku && execution != nil && execution.ExecutionID == row.ExecutionID && !execution.Terminal()
		switch {
		case len(row.TargetReceipts) == 1 && row.TargetReceipts[0].Status == model.ToolAccepted:
			dispatch.StartedThreadID = row.TargetReceipts[0].ThreadID
			m.Text = "Thread started"
		case row.CompletedAt > 0 && !row.IsError && row.Result.OK && row.Result.ThreadID != "":
			dispatch.StartedThreadID = row.Result.ThreadID
			m.Text = "Thread started"
		case active:
			dispatch.Pending = true
			m.Text = "Dispatching task"
		case len(row.TargetReceipts) == 1:
			receipt := row.TargetReceipts[0]
			dispatch.Status = receipt.Status
			if receipt.ThreadID != "" {
				m.Text = "Thread created"
			} else if receipt.Status == model.ToolNotCalled {
				m.Text = "Task was not dispatched"
			} else if receipt.Status == model.ToolUncertain {
				m.Text = "Dispatch unconfirmed"
			}
		case row.Interrupted || model.LegacyChiefToolInterruption(row.Result.Error):
			dispatch.Status, m.Text = model.ToolUncertain, "Dispatch unconfirmed"
		}
		return m, true
	case row.Type == "tool-operation" && row.Name == "send_to_thread" && row.ExecutionID != "" && len(row.TargetReceipts) > 0:
		m.Role, m.Text, m.TargetReceipts = "chief", "Task input delivery", row.TargetReceipts
		return m, true
	case row.Type == "tool-operation" && row.Name == "talk" && row.ExecutionID != "" &&
		row.CompletedAt > 0 && !row.IsError && row.Result.OK && strings.TrimSpace(row.Arguments.Text) != "":
		m.Role, m.Text = "chief", row.Arguments.Text
		return m, true
	}
	return conversationMessage{}, false
}

type conversationSource struct {
	thread model.ThreadRecord
	index  int
	row    conversationMessage
}

// Audit creation times never decrease within a coordinator transcript. Merge
// the newest end of each session, breaking ties by persisted session and row
// order. A cursor denotes an immutable row, so new arrivals do not shift pages.
func mokuConversationPage(ctx context.Context, threads []model.ThreadRecord, before string) (json.RawMessage, error) {
	sources := []conversationSource{}
	for _, t := range threads { // Newer sessions are prepended to the store's thread order.
		if t.Moku || t.MokuHistory {
			sources = append(sources, conversationSource{thread: t, index: len(t.Transcript)})
		}
	}
	var boundary int64
	boundarySource := -1
	if before != "" {
		owner, rawIndex, _ := strings.Cut(before, "/")
		index, err := strconv.Atoi(rawIndex)
		for i, s := range sources {
			if s.thread.ID == owner && err == nil && index >= 0 && index < len(s.thread.Transcript) {
				if row, ok := dialogueMessage(&s.thread, s.thread.Transcript[index]); ok {
					boundary, boundarySource, sources[i].index = row.CreatedAt, i, index
				}
				break
			}
		}
		if boundarySource < 0 {
			return nil, errors.New("unknown Chief conversation cursor")
		}
	}
	advance := func(i int) {
		s := &sources[i]
		for s.index--; s.index >= 0 && ctx.Err() == nil; s.index-- {
			row, ok := dialogueMessage(&s.thread, s.thread.Transcript[s.index])
			if ok && (boundary == 0 || row.CreatedAt < boundary || row.CreatedAt == boundary && i >= boundarySource) {
				if row.FailureID != "" && !s.thread.Moku && row.ResendState == "ready" {
					row.ResendState = "unavailable"
				}
				s.row = row
				return
			}
		}
	}
	for i := range sources {
		advance(i)
	}
	page := struct {
		CommandRowIDs bool                  `json:"commandRowIds"`
		Messages      []conversationMessage `json:"messages"`
		Before        string                `json:"before,omitempty"`
	}{CommandRowIDs: true, Messages: []conversationMessage{}}
	size, cursor := 0, ""
	for {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		newest := -1
		for i, s := range sources {
			if s.index >= 0 && (newest < 0 || s.row.CreatedAt > sources[newest].row.CreatedAt) {
				newest = i
			}
		}
		if newest < 0 {
			break
		}
		s := &sources[newest]
		// Each audit record already contains its escaped text and file names.
		// Allow a large individual user message to occupy a page by itself.
		cost := len(s.thread.Transcript[s.index])
		if len(page.Messages) >= 64 || len(page.Messages) > 0 && size+cost > 1024*1024 {
			page.Before = cursor
			break
		}
		size += cost
		page.Messages = append(page.Messages, s.row)
		cursor = s.thread.ID + "/" + strconv.Itoa(s.index)
		advance(newest)
	}
	slices.Reverse(page.Messages)
	return json.Marshal(page)
}
