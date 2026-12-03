package moku

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strconv"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
)

type toolFlight struct {
	fingerprint string
	done        chan struct{}
	result      json.RawMessage
	err         error
}

var errStoredTool = errors.New("Chief tool delivery already recorded")
var errToolIdentityConflict = errors.New("native tool delivery identity reused with different arguments or tool")

type storedTool struct {
	TargetReceipts                    []model.ChiefToolTarget
	ID                                string
	Fingerprint                       string
	CompletedAt                       int64
	IsError, CallerError, Interrupted bool
	Result                            json.RawMessage
}

func (s storedTool) reply() (json.RawMessage, error) {
	if s.CompletedAt == 0 {
		if len(s.TargetReceipts) > 0 {
			facts, _ := json.Marshal(s.TargetReceipts)
			return nil, fmt.Errorf("Chief tool outcome is unconfirmed; current target receipts: %s", facts)
		}
		return nil, fmt.Errorf("Chief tool outcome is unconfirmed; inspect receipt %s", s.ID)
	}
	if !s.IsError {
		return s.Result, nil
	}
	var message struct{ Error string }
	if err := json.Unmarshal(s.Result, &message); err != nil {
		return nil, err
	}
	err := errors.New(message.Error)
	if s.CallerError {
		err = plugin.CallerError(err)
	}
	return nil, err
}

type toolIdentity struct{ operation, fingerprint string }

func nativeToolIdentity(owner, execution, key, name string, args json.RawMessage) (toolIdentity, error) {
	if key == "" {
		return toolIdentity{operation: newID()}, nil
	}
	// Only compare arguments after the adapter has identified the invocation.
	value, err := model.Decode(args)
	if err != nil {
		return toolIdentity{}, err
	}
	canonical, err := json.Marshal(value)
	if err != nil {
		return toolIdentity{}, err
	}
	return toolIdentity{operation: plugin.ToolDeliveryKey("chief-tool-v1", owner, execution, key), fingerprint: plugin.ToolDeliveryKey(name, string(canonical))}, nil
}

func (id toolIdentity) lookup(record *model.ThreadRecord) (storedTool, bool, error) {
	if id.fingerprint != "" {
		for i := len(record.Transcript) - 1; i >= 0; i-- {
			var header struct{ ID string }
			if err := json.Unmarshal(record.Transcript[i], &header); err != nil {
				return storedTool{}, false, err
			}
			if header.ID != id.operation {
				continue
			}
			var item storedTool
			if err := json.Unmarshal(record.Transcript[i], &item); err != nil {
				return storedTool{}, false, err
			}
			if item.Fingerprint != id.fingerprint {
				return storedTool{}, false, errToolIdentityConflict
			}
			return item, true, nil
		}
	}
	return storedTool{}, false, nil
}

func (c *Coordinator) invokeTool(ctx context.Context, owner, execution, name string, call plugin.ToolCall, identity toolIdentity, args json.RawMessage, validate func(json.RawMessage) error, description ThreadCreationDescription) (result json.RawMessage, returned error) {
	operation, fingerprint := identity.operation, identity.fingerprint
	if fingerprint != "" {
		flight := &toolFlight{fingerprint: fingerprint, done: make(chan struct{})}
		if entry, loaded := c.toolFlights.LoadOrStore(operation, flight); loaded {
			pending := entry.(*toolFlight)
			if pending.fingerprint != fingerprint {
				return nil, errToolIdentityConflict
			}
			select {
			case <-ctx.Done():
				return nil, ctx.Err()
			case <-pending.done:
				return model.CloneRaw(pending.result), pending.err
			}
		}
		defer func() {
			flight.result, flight.err = model.CloneRaw(result), returned
			close(flight.done)
			c.toolFlights.Delete(operation)
		}()
	}

	callID := newID()
	invokeErr := plugin.CallerError(validate(args))
	row := map[string]any{"type": "tool-operation", "id": operation, "executionId": execution, "callId": callID,
		"invocationId": newID(), "harnessCallId": call.CallID, "name": name, "arguments": args}
	if fingerprint != "" {
		row["fingerprint"] = fingerprint
	}
	var ids []string
	if invokeErr == nil && (name == "create_thread" || name == "send_to_thread") {
		ids = []string{""}
		if name == "send_to_thread" {
			arguments, err := model.DecodeObject(args)
			if err != nil {
				return nil, err
			}
			ids, invokeErr = sendTargetIDs(arguments)
		}
		if invokeErr == nil {
			targets := make([]model.ChiefToolTarget, len(ids))
			for i, id := range ids {
				targets[i] = model.ChiefToolTarget{ReceiptID: owner + "/" + operation + "/" + strconv.Itoa(i), ThreadID: id, Status: model.ToolNotCalled}
			}
			row["targetReceipts"] = targets
			ctx = (model.ChiefToolTargetRef{Owner: owner, Operation: operation}).Context(ctx)
		}
	}

	var saved storedTool
	err := c.config.UpdateThread(ctx, owner, func(record *model.ThreadRecord) error {
		var found bool
		var err error
		saved, found, err = identity.lookup(record)
		if err != nil {
			return err
		}
		if found {
			return errStoredTool
		}
		current := record.Observation.LatestExecution
		if current == nil || current.ExecutionID != execution || current.Terminal() {
			return errors.New("Chief tool execution is no longer active")
		}
		return appendTranscriptItem(record, row)
	})
	if errors.Is(err, errStoredTool) {
		return saved.reply()
	}
	if err != nil {
		return nil, err
	}
	if invokeErr == nil {
		result, invokeErr = c.executeTool(ctx, name, args, ids, description)
	}
	if invokeErr == nil && (len(result) > 8*1024*1024 || !json.Valid(result)) {
		invokeErr = errors.New("Chief tool result exceeds the JSON boundary")
	}
	var caller *plugin.ToolCallError
	if invokeErr != nil {
		result, _ = json.Marshal(map[string]any{"error": toolErrorMessage(invokeErr)})
	}
	completed, recordErr := c.completeTool(ctx, owner, execution, callID, result, invokeErr != nil, errors.As(invokeErr, &caller), ctx.Err() != nil)
	if recordErr != nil {
		return nil, toolInvocationFailure(invokeErr, recordErr)
	}
	if completed.IsError && !completed.Interrupted && invokeErr != nil {
		return nil, invokeErr
	}
	return completed.reply()
}

// A port can fail before it reaches Runtime, or after native delivery began.
// Only the Runtime handoff can distinguish those cases after a crash.
func (c *Coordinator) finishTarget(ctx context.Context, threadID string, sent SendResult, sendErr error) (model.ChiefToolTarget, error) {
	var known model.ChiefToolTarget
	ref, ok := model.ChiefToolTargetFrom(ctx)
	if !ok {
		return known, errors.New("Chief tool target has no receipt")
	}
	err := c.config.UpdateThread(context.WithoutCancel(ctx), ref.Owner, func(owner *model.ThreadRecord) error {
		return ref.Update(owner, true, func(target *model.ChiefToolTarget) error {
			// The admission transaction owns a settled receipt. In particular,
			// a later port error can report a different "latest" execution.
			if target.Status == model.ToolAccepted || target.Status == model.ToolRejected {
				known = *target
				return errStoredTool
			}
			before := *target
			if threadID != "" && target.ThreadID != "" && threadID != target.ThreadID {
				return errors.New("Chief tool result belongs to another Thread")
			}
			if sendErr == nil && target.ExecutionID != "" && sent.ExecutionID != target.ExecutionID {
				return errors.New("Chief tool result belongs to another execution")
			}
			if target.ThreadID == "" {
				target.ThreadID = threadID
			}
			if target.ExecutionID == "" {
				target.ExecutionID = sent.ExecutionID
			}
			if sendErr == nil {
				target.Status = model.ToolAccepted
				target.StartedNewExecution = sent.StartedNewExecution
			} else if target.Status == model.ToolNotCalled && ctx.Err() == nil {
				target.Status = model.ToolRejected
			}
			known = *target
			if known == before {
				return errStoredTool
			}
			return nil
		})
	})
	if errors.Is(err, errStoredTool) {
		err = nil
	}
	return known, err
}
