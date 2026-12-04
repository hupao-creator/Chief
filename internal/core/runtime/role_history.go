package runtime

import (
	"context"
	"encoding/json"
	"errors"
	"path"
	"slices"
	"strconv"
	"strings"
	"sync/atomic"
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/internal/core/store"
)

const roleHistoryPrefix = "role-continuity:"

func roleHistoryKey(id string) string { return roleHistoryPrefix + id }

// Evidence contains only IDs of events acknowledged by this Report slot. The
// immutable lifecycle event remains the sole owner of its original summary.
type roleContinuity struct {
	Generation string   `json:"generation"`
	Status     string   `json:"status,omitempty"`
	Attempt    string   `json:"attempt,omitempty"`
	BatchID    string   `json:"batchId,omitempty"`
	Evidence   []string `json:"evidence,omitempty"`
}
type reportBatch struct {
	plugin.BackgroundBatchInput
	scope string
}
type reportBatchKey struct{}

// A bound batch, a pending approval and cancellation recovery can all reach
// Open without resolving the next idle configuration. Never give their
// retained native state to a different account, including on an Alpha store
// with no recorded identity. Already-open owners keep serving their own work.
func (r *Runtime) checkRoleOpen(ctx context.Context, h plugin.Harness, t model.ThreadRecord) (string, error) {
	if _, ok := h.(plugin.RoleSessionIdentity); !ok {
		return "", nil
	}
	snap := r.config.Store.Snapshot()
	key := "moku-applied-settings"
	if !t.Moku {
		if snap.Has("thread:" + t.ID) {
			return "", nil
		}
		found, err := snap.Get("private-session-index:"+t.ID, &key)
		if err != nil || !found {
			return "", err
		}
	}
	var saved struct{ NativeIdentity string }
	configured, err := snap.Get(key, &saved)
	if err != nil {
		return "", err
	}
	identity, err := plugin.NativeRoleIdentity(ctx, h, t.Cwd, t.Settings)
	if err != nil {
		return "", err
	}
	empty := model.IsNull(t.SessionState)
	if t.Moku {
		empty = !configured && t.IsEmptyChiefShell()
	}
	if identity == saved.NativeIdentity || saved.NativeIdentity == "" && empty {
		return identity, nil
	}
	if exe := t.Observation.LatestExecution; exe != nil && !exe.Terminal() && t.Observation.BackgroundWork == nil {
		// This process has no native owner for the foreground. Settle its
		// host execution offline, just as when a handle closes. Independent
		// native background work still requires cleanup by its original owner.
		err = r.updateSessionThread(ctx, t.ID, func(current *model.ThreadRecord) error {
			e := current.Observation.LatestExecution
			if current.HarnessID != t.HarnessID || current.Observation.BackgroundWork != nil || e == nil || e.ExecutionID != exe.ExecutionID || e.Terminal() {
				return plugin.ErrRoleNativeOwnerChanged
			}
			state, err := h.SessionState().Settle(plugin.SettleRequest{SessionState: current.SessionState, ExecutionID: e.ExecutionID, Outcome: "interrupted", FinishedAt: time.Now().UnixMilli()})
			if err != nil {
				return err
			}
			observation, err := h.SessionState().Project(state)
			if err != nil {
				return err
			}
			if err = validateObservation(observation); err != nil {
				return err
			}
			current.SessionState, current.Observation = state, observation
			return nil
		})
		if err != nil {
			return "", err
		}
	}
	return "", plugin.ErrRoleNativeOwnerChanged
}

// When executionId is missing, the presence of the private retry payload
// identifies a startup failure. The reader needs none of its contents.
type historyFieldPresent bool

func (p *historyFieldPresent) UnmarshalJSON([]byte) error {
	*p = true
	return nil
}

func chiefHistoryRow(owner string, raw json.RawMessage) []plugin.RoleHistoryItem {
	var row struct {
		ID, Type, Role, Status, Name, Content, Presentation string
		ExecutionID                                         json.RawMessage
		ResendRequest                                       historyFieldPresent
		SystemEvent, IsError, CallerError, Interrupted      bool
		CompletedAt                                         int64
		Arguments                                           struct{ Text string }
		Result                                              struct {
			OK    bool
			Error string
		}
		Attachments    []struct{ Name string }
		TargetReceipts []model.ChiefToolTarget
	}
	if json.Unmarshal(raw, &row) != nil || row.ID == "" || row.SystemEvent || (row.Presentation != "" && row.Presentation != "visible") {
		return nil
	}
	var executionID string
	if row.ExecutionID != nil && (json.Unmarshal(row.ExecutionID, &executionID) != nil || executionID == "") {
		return nil
	}
	id := owner + "/" + row.ID
	switch {
	case row.Type == "message" && row.Role == "user" && row.Status == "complete":
		// Alpha wrote admitted user rows without either field. Later startup
		// failures save a retry request but have no admitted execution.
		if executionID == "" && row.ResendRequest {
			return nil
		}
		item := plugin.RoleHistoryItem{ID: id, Kind: "user", Text: row.Content, AttachmentCount: len(row.Attachments)}
		for _, file := range row.Attachments {
			if name := path.Base(strings.ReplaceAll(file.Name, "\\", "/")); name != "." && name != "/" {
				item.Files = append(item.Files, name)
			}
		}
		if item.Text != "" || item.AttachmentCount > 0 {
			return []plugin.RoleHistoryItem{item}
		}
	case row.Type == "tool-operation" && row.CompletedAt > 0 && executionID != "":
		switch row.Name {
		case "talk":
			if row.Result.OK && !row.IsError && !row.Interrupted && strings.TrimSpace(row.Arguments.Text) != "" {
				return []plugin.RoleHistoryItem{{ID: id, Kind: "talk", Text: row.Arguments.Text}}
			}
		case "create_thread", "send_to_thread":
			targets := row.TargetReceipts
			if len(targets) == 0 && !row.CallerError {
				targets = model.LegacyChiefToolTargets(raw)
			}
			if len(targets) == 0 {
				status := "unknown"
				if row.CallerError || row.IsError && !row.Interrupted && !model.LegacyChiefToolInterruption(row.Result.Error) {
					status = "failed"
				}
				return []plugin.RoleHistoryItem{{ID: id, Kind: row.Name, Status: status}}
			}
			items := make([]plugin.RoleHistoryItem, 0, len(targets))
			for i, target := range targets {
				switch target.Status {
				case model.ToolAccepted, model.ToolNotCalled, model.ToolRejected, model.ToolUncertain:
				default:
					target.Status = model.ToolUncertain
				}
				items = append(items, plugin.RoleHistoryItem{ID: id + "/" + strconv.Itoa(i), Kind: row.Name, ThreadID: target.ThreadID, ExecutionID: target.ExecutionID, Status: target.Status})
			}
			return items
		}
	}
	return nil
}

func (r *Runtime) chiefHistory(ctx context.Context, snap store.Snapshot) ([]plugin.RoleHistoryItem, error) {
	threads, err := r.cachedThreads(snap)
	if err != nil {
		return nil, err
	}
	// The owner list is newest-first. Within each archived owner the durable
	// transcript order resolves equal timestamps and native callback races.
	var latest []plugin.RoleHistoryItem
	for _, thread := range threads {
		if !thread.MokuHistory {
			continue
		}
		for i := len(thread.Transcript) - 1; i >= 0; i-- {
			if err := ctx.Err(); err != nil {
				return nil, err
			}
			items := chiefHistoryRow(thread.ID, thread.Transcript[i])
			slices.Reverse(items)
			latest = append(latest, items...)
			if len(latest) >= 2*plugin.RoleHistoryLimit {
				break
			}
		}
		if len(latest) >= 2*plugin.RoleHistoryLimit {
			break
		}
	}
	slices.Reverse(latest)
	return latest, nil
}

func reportEvents(snap store.Snapshot, scope string, ids []string) ([]store.HistoryEntry, error) {
	if len(ids) == 0 {
		return nil, nil
	}
	filters := []store.Filter{{Types: []string{"execution.completed"}, Sources: []string{"application"}, SubjectKinds: []string{"thread"}, SubjectTypeIDs: []string{"agent"}, Scope: scope}}
	entries, _, err := snap.QueryHistory(store.HistoryQuery{Filters: filters, EventIDs: ids, Limit: 1000})
	return entries, err
}

func reportHistory(snap store.Snapshot, batch reportBatch, evidence []string) ([]plugin.RoleHistoryItem, error) {
	entries, err := reportEvents(snap, batch.scope, evidence)
	if err != nil {
		return nil, err
	}
	items := make([]plugin.RoleHistoryItem, 0, len(batch.Reports)+len(entries))
	for _, event := range entries {
		if slices.Contains(batch.EventIDs, event.ID) {
			continue
		}
		var exe model.PublicExecution
		if err := json.Unmarshal(event.Data, &exe); err != nil {
			return nil, err
		}
		if exe.Status != "completed" || exe.ExecutionID == "" {
			continue
		}
		// Selection runs newest-first. Keep each saved document adjacent to
		// its delivered evidence, giving that event the first budget claim.
		for _, ref := range batch.Reports {
			if ref.ThreadID == event.Subject.ID && ref.ExecutionID == exe.ExecutionID {
				items = append(items, plugin.RoleHistoryItem{Kind: "report", ID: ref.ID, Revision: &ref.Revision, ThreadID: ref.ThreadID, ExecutionID: ref.ExecutionID})
			}
		}
		item := plugin.RoleHistoryItem{ID: event.ID, Kind: "execution.completed", ThreadID: event.Subject.ID, ExecutionID: exe.ExecutionID}
		if exe.Summary != nil {
			item.Text = *exe.Summary
		}
		items = append(items, item)
	}
	return items, nil
}

// Called by the owned Send worker. Admission may already have returned when
// native acceptance arrives (Claude echoes even arrive after Send returns).
// Serialize preparation through Send so overlapping admissions see the exact
// pre-write fence of their predecessor. An old callback can only update its
// captured generation and attempt, including after a switch back to the same ID.
func (r *Runtime) sendRoleInput(ctx, sendCtx context.Context, owner *threadHandle, req plugin.SendRequest, started bool) error {
	if started && owner.roleIdentity != "" {
		t, err := r.sessionThread(owner.id)
		if err != nil {
			return err
		}
		identity, err := plugin.NativeRoleIdentity(sendCtx, owner.harness, t.Cwd, t.Settings)
		if err != nil {
			return err
		}
		if identity != owner.roleIdentity {
			return plugin.ErrRoleNativeOwnerChanged
		}
	}
	batch, isReport := ctx.Value(reportBatchKey{}).(reportBatch)
	if !owner.moku && !isReport || req.FollowUpOnly {
		return r.sendChiefToolTarget(ctx, sendCtx, owner, req, started)
	}
	snap := r.config.Store.Snapshot()
	key := roleHistoryKey(owner.id)
	var state roleContinuity
	ok, err := snap.Get(key, &state)
	if err != nil {
		return err
	}
	if ok && state.Status == "pending" {
		owner.roleSendMu.Lock()
		defer owner.roleSendMu.Unlock()
		snap = r.config.Store.Snapshot()
		ok, err = snap.Get(key, &state)
		if err != nil {
			return err
		}
	}
	if !ok || (!isReport && state.Status != "pending") {
		return r.sendChiefToolTarget(ctx, sendCtx, owner, req, started)
	}
	if isReport {
		work, exists, err := snap.Work(batch.ConsumerID)
		if err != nil {
			return err
		}
		if !exists || work.ID != batch.BatchID {
			return errors.New("background batch replaced before native send")
		}
		if state.Status == "uncertain" && state.BatchID == work.ID && started {
			return errors.New("the previous Report handoff has no native delivery confirmation")
		}
	}
	pending := state.Status == "pending"
	if pending {
		var items []plugin.RoleHistoryItem
		role := "chief"
		if isReport {
			role = "report"
			items, err = reportHistory(snap, batch, state.Evidence)
		} else {
			items, err = r.chiefHistory(sendCtx, snap)
		}
		if err != nil {
			return err
		}
		req.Handoff = plugin.BoundRoleHandoff(role, items, req.Input, req.ContextEntries)
	}
	attempt, err := newID()
	if err != nil {
		return err
	}
	var writing atomic.Bool
	checkpoint := func(accepted bool) error {
		if accepted && !writing.Load() {
			return errors.New("native confirmation preceded the input write fence")
		}
		_, err := r.config.Store.Update(context.WithoutCancel(sendCtx), func(tx *store.Tx) error {
			var latest roleContinuity
			ok, err := tx.Get(key, &latest)
			if err != nil {
				return err
			}
			if !ok || latest.Generation != state.Generation {
				return errors.New("role input owner replaced")
			}
			if !accepted {
				if !pending {
					return nil
				}
				if latest.Status != "pending" {
					return errors.New("role handoff already attempted")
				}
				latest.Attempt, latest.Status = attempt, "uncertain"
				if isReport {
					latest.BatchID = batch.BatchID
				}
			} else {
				if pending {
					if latest.Attempt != attempt {
						return errors.New("role handoff attempt replaced")
					}
					latest.Status = "delivered"
					if req.Handoff == nil {
						latest.Status = "omitted"
					}
				}
				if isReport {
					// Only these immutable, actually delivered event IDs may be
					// consulted on a later switch. No lifecycle outcome backfill.
					for _, id := range batch.EventIDs {
						if !slices.Contains(latest.Evidence, id) {
							latest.Evidence = append(latest.Evidence, id)
						}
					}
					if n := len(latest.Evidence) - 2*plugin.RoleHistoryLimit; n > 0 {
						latest.Evidence = latest.Evidence[n:]
					}
				}
			}
			return tx.Put(key, latest)
		})
		if !accepted && err == nil {
			writing.Store(true)
		}
		return err
	}
	req.Delivery = &plugin.InputDelivery{OnBeforeWrite: func() error {
		if err := sendCtx.Err(); err != nil {
			return err
		}
		return checkpoint(false)
	}, OnAccepted: func() error { return checkpoint(true) }}
	err = r.sendChiefToolTarget(ctx, sendCtx, owner, req, started)
	if pending && err == nil && !writing.Load() {
		// An adapter that returned success without a target receipt left the
		// outcome unknown. Do not offer that block again on the next send.
		return checkpoint(false)
	}
	if pending && (err == plugin.ErrExecutionEnded || err == plugin.ErrFollowUpUnavailable) {
		// Both exact outcomes guarantee this input never reached the target.
		_, saveErr := r.config.Store.Update(context.WithoutCancel(sendCtx), func(tx *store.Tx) error {
			var latest roleContinuity
			ok, e := tx.Get(key, &latest)
			if e != nil || !ok || latest.Generation != state.Generation || latest.Attempt != attempt || latest.Status != "uncertain" {
				return e
			}
			latest.Attempt, latest.Status, latest.BatchID = "", "pending", ""
			return tx.Put(key, latest)
		})
		if saveErr != nil {
			return saveErr
		}
	}
	return err
}
