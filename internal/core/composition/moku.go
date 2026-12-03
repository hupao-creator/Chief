package composition

import (
	"context"
	"encoding/json"
	"errors"
	"github.com/hupao-creator/Chief/internal/platform/profile"
	"os"
	"path/filepath"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	core "github.com/hupao-creator/Chief/internal/core/runtime"
	"github.com/hupao-creator/Chief/internal/services/attachments"
	"github.com/hupao-creator/Chief/internal/services/moku"
)

func (b *Bootstrap) mokuConfiguration(cwd string) moku.Configuration {
	r := b.runtime
	config := moku.Configuration{
		DispatchOptions: r.DispatchOptions, SubscribeDispatchOptions: r.SubscribeDispatchOptions, SteerDispatchOptions: r.SteerDispatchOptions,
		Workspace: cwd, Harnesses: b.harnesses,
		HarnessEnabled: func(id string) bool { return b.disabled[id] == "" }, IsDeleting: r.IsDeleting,
		WithSettingsAdmission: r.WithConfigurationAdmission, PrepareSettings: r.PrepareSettings,
		GrepThreads: r.GrepThreads, OrdinaryThreadSummaries: r.OrdinaryThreadSummaries,
		Settings: r.Settings, Threads: r.Threads, Thread: r.Thread, UpdateThread: r.UpdateThread,
		ReadSessionConfiguration: func() (moku.SessionConfiguration, error) {
			value, err := r.ReadMokuConfiguration()
			return moku.SessionConfiguration{NativeIdentity: value.NativeIdentity, Unapplied: value.Unapplied, HarnessID: value.HarnessID, Settings: value.Settings, AppliedSettings: value.AppliedSettings, SettingsRevision: value.SettingsRevision, Cwd: value.Cwd}, err
		},
		EnsureSession: func(ctx context.Context, value moku.SessionConfiguration) (model.ThreadRecord, error) {
			return r.EnsureConfiguredMokuThread(ctx, core.MokuConfiguration{NativeIdentity: value.NativeIdentity, Unapplied: value.Unapplied, HarnessID: value.HarnessID, Settings: value.Settings, Cwd: value.Cwd, AppliedSettings: value.AppliedSettings, SettingsRevision: value.SettingsRevision})
		},
		ReplaceSession: func(ctx context.Context, id string, value moku.SessionConfiguration) (model.ThreadRecord, error) {
			return r.ReplaceConfiguredMokuThread(ctx, id, core.MokuConfiguration{NativeIdentity: value.NativeIdentity, Unapplied: value.Unapplied, HarnessID: value.HarnessID, Settings: value.Settings, Cwd: value.Cwd, AppliedSettings: value.AppliedSettings, SettingsRevision: value.SettingsRevision, PreserveHistory: value.PreserveHistory})
		},
		ConfigureSession: func(ctx context.Context, id string, revision int64, value moku.SessionConfiguration) error {
			return r.ConfigureMokuThread(ctx, id, revision, value.HarnessID, value.Settings, value.AppliedSettings, value.SettingsRevision, value.Cwd, value.NativeIdentity)
		},
		OpenSession: r.OpenMokuThread, CloseSession: r.CloseMokuThread, SendSession: r.SendMokuThread,
		PendingDeliveries: r.ReadyMokuDeliveries, SendDelivery: r.SendMokuDelivery,
		SubscribeCommitted: r.OnMokuThreadCommitted, SubscribeDiagnostics: b.subscribeDiagnostics,
		SubscribeUserThreadActions: r.SubscribeUserThreadActions,
		RemoveWorktree:             r.RemoveWorktree,
		CreateThread: func(ctx context.Context, request moku.CreateThreadRequest) (moku.CreatedThread, error) {
			result, err := r.CreateThread(ctx, core.CreateThreadRequest{ResolveSettings: request.ResolveSettings, TaskRole: request.TaskRole, HarnessID: request.HarnessID, Input: request.Input, Cwd: request.Cwd, Worktree: request.Worktree})
			return moku.CreatedThread{Record: result.Record, Execution: result.Execution, Acknowledgement: result.Acknowledgement, WorktreeName: result.WorktreeName, WorktreeNameAdjusted: result.WorktreeNameAdjusted, WorktreeNameNotice: result.WorktreeNameNotice}, err
		},
		SendThread: r.SendThread, AskThread: r.ReadThread, InterruptThreadFromMokuTool: r.InterruptThreadFromMokuTool, InterruptThreadTarget: r.InterruptThreadTarget, ClaimThreadInput: r.ClaimThreadInput, RespondThread: r.RespondThread,
		CanonicalizeInput:  b.attachments.CanonicalizeInput,
		RetainInput:        b.attachments.RetainInput,
		SuperThreadContext: b.superThreadContext,
		StageAttachments: func(ctx context.Context, raw json.RawMessage) (any, error) {
			var imports []attachments.Import
			if err := model.Unmarshal(raw, &imports); err != nil {
				return nil, err
			}
			return b.attachments.Stage(ctx, imports)
		},
		CollectContext: func(ctx context.Context, phase string, settings model.Settings) ([]plugin.ContextEntry, error) {
			catalogs := []plugin.BoundModelCatalog{}
			for _, id := range []string{"codex", "claude", "pi", "opencode"} {
				h := b.harnesses[id]
				if b.disabled[id] != "" {
					continue
				}
				catalogs = append(catalogs, plugin.BoundModelCatalog{ID: id, DisplayName: h.Descriptor().DisplayName, Load: func(ctx context.Context) (json.RawMessage, error) {
					return r.DispatchBenchmarks(id, settings.Moku), ctx.Err()
				}})
			}
			return b.contexts.CollectMokuContexts(ctx, phase, catalogs)
		},
		Ledger: b.ledger,
	}
	return config
}

// readOutputLocale is called at every background batch boundary, including
// reused native sessions; interface locale is not execution-language authority.
func readOutputLocale(ctx context.Context, p profile.Profile) (string, error) {
	if err := ctx.Err(); err != nil {
		return "", err
	}
	var value struct {
		Locale string `json:"locale"`
	}
	if err := profile.ReadPrivateJSON(filepath.Join(p.DataDir, "runtime", "output-locale.json"), &value); err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return "zh-CN", nil
		}
		return "", err
	}
	if value.Locale != "zh-CN" && value.Locale != "en-US" {
		return "", model.NewError("INVALID_OUTPUT_LOCALE", "Output locale must be zh-CN or en-US")
	}
	return value.Locale, nil
}
