// Package pi implements Pi's native RPC boundary in Go. The two embedded JS
// resources run only inside the external Harness; Chief starts no Node service.
package pi

import (
	"context"
	"encoding/json"
	"errors"
	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/internal/platform/discovery"
	"os"
	"path/filepath"
	"strings"
)

type Adapter struct {
	host     plugin.HostContext
	settings *settingsAPI
}

func New(host plugin.HostContext) *Adapter { return &Adapter{host: host, settings: newSettings(host)} }
func (a *Adapter) Close() error            { return a.settings.close() }
func (a *Adapter) RoleSessionIdentity(ctx context.Context, _ string, settings json.RawMessage) (string, error) {
	thread, err := normalizeThread(settings)
	if err != nil {
		return "", err
	}
	env, err := inheritedEnvironment(ctx, a.host)
	if err != nil {
		return "", err
	}
	home := env["PI_CODING_AGENT_DIR"]
	if home == "" {
		home = filepath.Join(env["HOME"], ".pi", "agent")
	}
	return discovery.RoleNamespace(env, home, discovery.RoleRoute{Provider: thread.Provider, Executable: thread.ExecutablePath}, filepath.Join(home, "auth.json"), filepath.Join(home, "models.json")), nil
}

func (*Adapter) Descriptor() plugin.HarnessDescriptor {
	return plugin.HarnessDescriptor{ID: "pi", DisplayName: "Pi Agent", Roles: plugin.StandardHarnessRoles(), ThreadCapabilities: plugin.ThreadCapabilities{Instructions: true, ThreadContext: true, SendContext: true, ToolModes: []string{"exclusive"}}}
}
func (*Adapter) DefaultSettings() json.RawMessage         { return json.RawMessage(`{"threadSettings":{}}`) }
func (a *Adapter) Settings() plugin.HarnessSettings       { return a.settings }
func (*Adapter) SessionState() plugin.SessionStateAdapter { return stateAdapter{} }
func (*Adapter) Metadata() plugin.ThreadMetadataAdapter   { return plugin.GeneratedThreadMetadata{} }
func (a *Adapter) Open(ctx context.Context, input plugin.OpenContext) (plugin.Handle, error) {
	handle, err := openThread(ctx, a.host, input)
	if err != nil {
		return nil, err
	}
	return plugin.WithGeneratedThreadMetadata(ctx, input, handle, func(ctx context.Context, request plugin.PromptRequest, source json.RawMessage) (plugin.PromptResult, error) {
		settings, err := a.settings.PromptSettings(a.DefaultSettings(), source)
		if err != nil {
			return plugin.PromptResult{}, err
		}
		request.Settings = settings
		return a.Complete(ctx, request)
	}), nil
}
func (a *Adapter) Detect(ctx context.Context, cwd string) (plugin.Installation, error) {
	path, err := resolveExecutable(ctx, a.host, cwd, "")
	if ctx.Err() != nil {
		return plugin.Installation{}, ctx.Err()
	}
	if err != nil {
		var nativeError *model.Error
		missing := errors.As(err, &nativeError) && nativeError.Code == "HARNESS_EXECUTABLE_NOT_FOUND"
		if missing || errors.Is(err, os.ErrNotExist) || strings.Contains(err.Error(), "not found") || strings.Contains(err.Error(), "executable file not found") {
			a.settings.recordInstallation(cwd, "")
			return plugin.Installation{Status: "missing"}, nil
		}
		return plugin.Installation{}, err
	}
	a.settings.recordInstallation(cwd, path)
	return plugin.Installation{Status: "installed", ExecutablePath: path}, nil
}
func (a *Adapter) Probe(ctx context.Context, input plugin.SettingsRequest, _ string) (plugin.Availability, error) {
	raw, err := a.settings.DefaultThread(input.Settings)
	if err != nil {
		return plugin.Availability{}, err
	}
	settings, err := normalizeThread(raw)
	if err != nil {
		return plugin.Availability{}, err
	}
	observed, err := a.settings.observe(ctx, settings, input.Cwd, false, false)
	if err != nil {
		if ctx.Err() != nil {
			return plugin.Availability{}, ctx.Err()
		}
		return plugin.Availability{Available: false, Reason: err.Error()}, nil
	}
	if observed.State.Model == nil {
		return plugin.Availability{Available: false, Reason: "Pi has no configured model. Run pi /login to configure authentication."}, nil
	}
	m := observed.State.Model
	if settings.Provider != "" && m.Provider != settings.Provider || settings.Model != "" && m.ID != settings.Model || settings.ThinkingLevel != "" && observed.State.ThinkingLevel != settings.ThinkingLevel {
		return plugin.Availability{Available: false, Reason: "Pi could not apply selected provider/model/thinking configuration"}, nil
	}
	return plugin.Availability{Available: true}, nil
}
func (a *Adapter) Fork(ctx context.Context, input plugin.ForkRequest) (plugin.ForkResult, error) {
	if err := ctx.Err(); err != nil {
		return plugin.ForkResult{}, err
	}
	var selector struct {
		ExecutionID string `json:"executionId,omitempty"`
	}
	if !model.IsNull(input.Request) {
		if err := model.Unmarshal(input.Request, &selector); err != nil {
			return plugin.ForkResult{}, err
		}
	}
	state, err := decodeState(input.Source.SessionState)
	if err != nil {
		return plugin.ForkResult{}, err
	}
	for _, e := range state.Executions {
		if !e.Terminal() {
			return plugin.ForkResult{}, errors.New("wait for Pi Execution to finish before forking")
		}
	}
	if state.NativeSessionJSONL == "" {
		return plugin.ForkResult{}, errors.New("Pi has no persisted native session to fork; complete conversation first")
	}
	if selector.ExecutionID != "" {
		state, err = forkExecution(state, selector.ExecutionID)
		if err != nil {
			return plugin.ForkResult{}, err
		}
	}
	state.ForkSource = &ForkSource{JSONL: state.NativeSessionJSONL}
	state.SessionFile = ""
	state.LatestExecutionID = nil
	raw, err := json.Marshal(state)
	return plugin.ForkResult{SessionState: raw, Settings: input.Source.Settings, MetadataState: input.Source.MetadataState}, err
}
func catalogReferences(observed observation) (json.RawMessage, error) {
	models := []model.Object{}
	if observed.State.Model != nil {
		for _, m := range observed.Models {
			if m.Provider == observed.State.Model.Provider {
				entry := model.Object{"selector": m.ID, "provider": m.Provider, "model": m.ID, "displayName": m.Name}
				entry["provenance"] = model.Object{"kind": "unknown"}
				models = append(models, entry)
			}
		}
	}
	return json.Marshal(model.Object{"models": models})
}

var _ plugin.Harness = (*Adapter)(nil)
var _ plugin.Forker = (*Adapter)(nil)
var _ plugin.PromptCompleter = (*Adapter)(nil)
var _ plugin.AvailabilityProbe = (*Adapter)(nil)
