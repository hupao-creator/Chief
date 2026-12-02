package runtime

import (
	"context"
	"errors"
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/internal/core/store"
)

// The child shell and input acceptance already have owning store transactions.
// Attach the Chief receipt there so a process exit cannot hide either fact.
func recordChiefToolTarget(ctx context.Context, tx *store.Tx, thread, execution, status string, started bool) error {
	ref, ok := model.ChiefToolTargetFrom(ctx)
	if !ok {
		return nil
	}
	var owner model.ThreadRecord
	found, err := tx.Get("thread:"+ref.Owner, &owner)
	if err != nil {
		return err
	}
	if !found {
		return errors.New("Chief tool receipt owner missing")
	}
	err = ref.Update(&owner, status == model.ToolAccepted || (status == model.ToolNotCalled && execution != ""), func(target *model.ChiefToolTarget) error {
		if target.ThreadID != "" && target.ThreadID != thread {
			return errors.New("Chief tool receipt target changed")
		}
		if target.Status == model.ToolAccepted || target.Status == model.ToolRejected {
			return errors.New("Chief tool target already settled")
		}
		if target.Status == model.ToolUncertain && target.ExecutionID != execution {
			return errors.New("Chief tool target has another pending execution")
		}
		target.ThreadID = thread
		target.ExecutionID = execution
		target.StartedNewExecution = started
		target.Status = status
		return nil
	})
	if err != nil {
		return err
	}
	owner.Revision++
	owner.UpdatedAt = max(owner.UpdatedAt, time.Now().UnixMilli())
	return tx.Put("thread:"+owner.ID, owner)
}

// A created child exists as soon as its shell transaction commits, even if the
// initial send never reaches native admission. Preserve that identity without
// claiming the input was delivered.
func recordChiefToolChild(ctx context.Context, tx *store.Tx, thread string) error {
	ref, ok := model.ChiefToolTargetFrom(ctx)
	if !ok {
		return nil
	}
	var owner model.ThreadRecord
	found, err := tx.Get("thread:"+ref.Owner, &owner)
	if err != nil {
		return err
	}
	if !found {
		return errors.New("Chief tool receipt owner missing")
	}
	err = ref.Update(&owner, false, func(target *model.ChiefToolTarget) error {
		if target.ThreadID != "" && target.ThreadID != thread {
			return errors.New("Chief tool receipt target changed")
		}
		if target.Status == model.ToolAccepted || target.Status == model.ToolRejected {
			return errors.New("Chief tool target already settled")
		}
		target.ThreadID = thread
		return nil
	})
	if err != nil {
		return err
	}
	owner.Revision++
	owner.UpdatedAt = max(owner.UpdatedAt, time.Now().UnixMilli())
	return tx.Put("thread:"+owner.ID, owner)
}

// Record the reserved execution before crossing into the native adapter. Only
// Runtime's proven untouched ErrExecutionEnded path may change that reservation.
func (r *Runtime) sendChiefToolTarget(ctx, sendCtx context.Context, owner *threadHandle, request plugin.SendRequest, started bool) error {
	if _, ok := model.ChiefToolTargetFrom(ctx); !ok {
		return owner.native.Send(sendCtx, request)
	}
	checkpoint := func(commit context.Context, status string) error {
		_, err := r.config.Store.Update(commit, func(tx *store.Tx) error {
			return recordChiefToolTarget(ctx, tx, owner.id, request.ExecutionID, status, started)
		})
		return err
	}
	if err := checkpoint(sendCtx, model.ToolUncertain); err != nil {
		return err
	}
	err := owner.native.Send(sendCtx, request)
	// These exact adapter outcomes guarantee that this input was untouched.
	// A crash before the successor reservation should preserve that knowledge.
	if err == plugin.ErrExecutionEnded || err == plugin.ErrFollowUpUnavailable {
		if saveErr := checkpoint(context.WithoutCancel(sendCtx), model.ToolNotCalled); saveErr != nil {
			return saveErr
		}
	}
	return err
}
