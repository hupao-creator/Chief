package model

import (
	"context"
	"encoding/json"
	"errors"
	"strconv"
	"strings"
)

// A receipt belongs to one target of one Chief tool operation. An execution ID
// on an uncertain receipt names the reservation, not a native acknowledgement.
type ChiefToolTarget struct {
	ReceiptID           string `json:"receiptId"`
	ThreadID            string `json:"threadId,omitempty"`
	ExecutionID         string `json:"executionId,omitempty"`
	Status              string `json:"status"`
	StartedNewExecution bool   `json:"startedNewExecution,omitempty"`
}

const (
	ToolNotCalled = "not-called"
	ToolUncertain = "uncertain"
	ToolAccepted  = "accepted"
	ToolRejected  = "rejected"
)

type ChiefToolTargetRef struct {
	Owner, Operation string
	Index            int
}

type chiefToolTargetKey struct{}

func (ref ChiefToolTargetRef) Context(ctx context.Context) context.Context {
	return context.WithValue(ctx, chiefToolTargetKey{}, ref)
}

func ChiefToolTargetFrom(ctx context.Context) (ChiefToolTargetRef, bool) {
	ref, ok := ctx.Value(chiefToolTargetKey{}).(ChiefToolTargetRef)
	return ref, ok
}

// Update edits only the tool row that reserved this slot. Runtime can commit
// it in the same store transaction as a child shell or an input acceptance.
func (ref ChiefToolTargetRef) Update(owner *ThreadRecord, allowSettled bool, change func(*ChiefToolTarget) error) error {
	if owner.ID != ref.Owner {
		return errors.New("Chief target receipt owner mismatch")
	}
	for i := len(owner.Transcript) - 1; i >= 0; i-- {
		raw := owner.Transcript[i]
		var header struct{ ID string }
		if err := json.Unmarshal(raw, &header); err != nil {
			return err
		}
		if header.ID != ref.Operation {
			continue
		}
		var row map[string]json.RawMessage
		if err := json.Unmarshal(raw, &row); err != nil {
			return err
		}
		if !allowSettled && row["completedAt"] != nil {
			return errors.New("Chief tool operation already settled")
		}
		var targets []ChiefToolTarget
		if err := json.Unmarshal(row["targetReceipts"], &targets); err != nil {
			return err
		}
		if ref.Index < 0 || ref.Index >= len(targets) {
			return errors.New("Chief target receipt missing")
		}
		if err := change(&targets[ref.Index]); err != nil {
			return err
		}
		var err error
		if row["targetReceipts"], err = json.Marshal(targets); err != nil {
			return err
		}
		// A late native acknowledgement can arrive after the Chief execution
		// closed. Refresh the interrupted result from the same durable facts.
		if string(row["interrupted"]) == "true" {
			recoverChiefTargetResult(row, targets)
		}
		owner.Transcript[i], err = json.Marshal(row)
		return err
	}
	return errors.New("Chief tool operation is unavailable")
}

// InterruptChiefTool settles an unfinished tool without inventing a rejection
// for an external action whose response was lost. Alpha rows may have no
// target receipts; their outcome remains unknown.
func InterruptChiefTool(raw json.RawMessage, at int64, reason string) (json.RawMessage, error) {
	var row map[string]json.RawMessage
	if err := json.Unmarshal(raw, &row); err != nil {
		return nil, err
	}
	var targets []ChiefToolTarget
	if v := row["targetReceipts"]; v != nil {
		if err := json.Unmarshal(v, &targets); err != nil {
			return nil, err
		}
	}
	if len(targets) == 0 {
		targets = LegacyChiefToolTargets(raw)
		if len(targets) > 0 {
			row["targetReceipts"], _ = json.Marshal(targets)
		}
	}
	row["completedAt"], _ = json.Marshal(at)
	row["interrupted"] = json.RawMessage("true")
	row["result"], _ = json.Marshal(map[string]any{"error": reason, "status": ToolUncertain})
	row["isError"] = json.RawMessage("true")
	recoverChiefTargetResult(row, targets)
	return json.Marshal(row)
}

func recoverChiefTargetResult(row map[string]json.RawMessage, targets []ChiefToolTarget) {
	if len(targets) == 0 {
		return
	}
	results := make([]map[string]any, 0, len(targets))
	all := true
	for _, target := range targets {
		if target.Status != ToolAccepted {
			all = false
		}
		result := target.Result()
		results = append(results, result)
	}
	var args struct{ Target json.RawMessage }
	_ = json.Unmarshal(row["arguments"], &args)
	batch := string(row["name"]) == `"send_to_thread"` && args.Target != nil
	if batch {
		row["result"], _ = json.Marshal(map[string]any{"ok": all, "results": results})
	} else {
		row["result"], _ = json.Marshal(results[0])
	}
	if all || batch {
		delete(row, "isError")
	} else {
		row["isError"] = json.RawMessage("true")
	}
}

// Alpha releases stored only these settlement reasons after losing a callback.
func LegacyChiefToolInterruption(reason string) bool {
	switch reason {
	case "Chief runtime restarted before the tool completed", "Chief execution terminated before tool completion", "Chief execution was interrupted during restart":
		return true
	}
	return false
}

// Result describes the durable facts available when a native reply is lost.
func (target ChiefToolTarget) Result() map[string]any {
	ok := target.Status == ToolAccepted
	result := map[string]any{"ok": ok, "status": target.Status, "receiptId": target.ReceiptID}
	if target.ThreadID != "" {
		result["threadId"] = target.ThreadID
	}
	if target.ExecutionID != "" {
		result["executionId"] = target.ExecutionID
	}
	if ok {
		result["startedNewExecution"] = target.StartedNewExecution
	} else {
		detail := "receipt " + target.ReceiptID
		if target.ThreadID != "" {
			detail += ", thread " + target.ThreadID
		}
		if target.ExecutionID != "" {
			detail += ", execution " + target.ExecutionID
		}
		result["error"] = "Chief input delivery: " + target.Status + " (" + detail + ")"
	}
	return result
}

// Read Alpha acknowledgements without rewriting their stored tool response.
// Only a successful result naming the child/target and execution proves
// acceptance. A missing callback or flat failure carries no such evidence.
func LegacyChiefToolTargets(raw json.RawMessage) []ChiefToolTarget {
	type acknowledgement struct {
		ThreadID, ExecutionID   string
		OK, StartedNewExecution bool
	}
	var row struct {
		ID, Name  string
		IsError   bool
		Arguments struct {
			ThreadID string
			Target   json.RawMessage
		}
		Result struct {
			acknowledgement
			Results []acknowledgement
		}
	}
	if json.Unmarshal(raw, &row) != nil || row.ID == "" {
		return nil
	}
	var ids []string
	switch row.Name {
	case "create_thread":
		ids = []string{""}
	case "send_to_thread":
		if row.Arguments.ThreadID != "" {
			ids = []string{row.Arguments.ThreadID}
		} else if json.Unmarshal(row.Arguments.Target, &ids) != nil || len(ids) > 100 {
			return nil
		}
	default:
		return nil
	}
	accepted := make(map[string]acknowledgement)
	if !row.IsError {
		results := row.Result.Results
		if row.Name == "create_thread" || row.Arguments.ThreadID != "" {
			results = []acknowledgement{row.Result.acknowledgement}
		}
		for _, result := range results {
			if result.OK && result.ThreadID != "" && result.ExecutionID != "" {
				accepted[result.ThreadID] = result
			}
		}
	}
	seen := make(map[string]bool, len(ids))
	var targets []ChiefToolTarget
	for _, id := range ids {
		id = strings.TrimSpace(id)
		if row.Name == "send_to_thread" && (id == "" || UTF16Length(id) > 128 || strings.ContainsRune(id, 0)) {
			return nil
		}
		if seen[id] {
			continue
		}
		seen[id] = true
		target := ChiefToolTarget{ReceiptID: row.ID + "/" + strconv.Itoa(len(targets)), ThreadID: id, Status: ToolUncertain}
		if row.Name == "create_thread" {
			id = row.Result.ThreadID
		}
		if ack, ok := accepted[id]; ok {
			target.ThreadID, target.ExecutionID = id, ack.ExecutionID
			target.Status = ToolAccepted
			target.StartedNewExecution = row.Name == "create_thread" || ack.StartedNewExecution
		}
		targets = append(targets, target)
	}
	return targets
}
