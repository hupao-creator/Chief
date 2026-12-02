package runtime

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"strings"
	"sync"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/internal/core/store"
	"github.com/hupao-creator/Chief/internal/platform/diagnostics"
	"github.com/hupao-creator/Chief/internal/services/workspaces"
)

type SettingsResult struct {
	Status           string         `json:"status"`
	SettingsRevision int64          `json:"settingsRevision"`
	Settings         model.Settings `json:"settings"`
}

// Backfill newly registered harnesses in installed profiles without changing
// the selected targets, execution profiles, or any existing harness settings.
func (r *Runtime) initializeHarnessSettings(tx *store.Tx) error {
	var settings model.Settings
	exists, err := tx.Get("settings", &settings)
	if err != nil {
		return err
	}
	var revision int64
	if !exists {
		var targets []string
		for _, id := range r.harnessIDs() {
			if r.config.Harnesses[id].Descriptor().SupportsRole(plugin.AgentThreadRole) {
				targets = append(targets, id)
			}
		}
		settings = model.DefaultSettings(targets)
	} else {
		if _, err = tx.Get("settings-revision", &revision); err != nil {
			return err
		}
	}
	changed := false
	for id, h := range r.config.Harnesses {
		if _, present := settings.Harnesses[id]; exists && present {
			continue
		}
		if settings.Harnesses == nil {
			settings.Harnesses = make(map[string]json.RawMessage)
		}
		settings.Harnesses[id] = h.DefaultSettings()
		changed = true
	}
	if exists {
		if !changed {
			return nil
		}
		if revision >= model.MaximumSafeInteger {
			return errors.New("settings revision exhausted")
		}
		revision++
	}
	if err := tx.Put("settings", settings); err != nil {
		return err
	}
	return tx.Put("settings-revision", revision)
}

func (r *Runtime) UpdateSettings(ctx context.Context, expected int64, settings model.Settings) (result SettingsResult, err error) {
	ctx = diagnostics.EnsureTrace(ctx)
	diagnostics.Event(ctx, "runtime.settings", "validating")
	defer func() {
		if result.Status == "conflict" {
			diagnostics.Event(ctx, "runtime.settings", "revision_conflict")
		} else {
			diagnostics.End(ctx, "runtime.settings", err)
		}
	}()
	if err := r.begin(); err != nil {
		return SettingsResult{}, err
	}
	defer r.operations.Done()
	if err := ctx.Err(); err != nil {
		return SettingsResult{}, err
	}
	var validated *model.Settings
	unlock := r.tryConfigurationLock(ctx)
	if unlock == nil {
		// Admission may spend seconds in the native Harness. An already applied
		// choice still passes the normal validators and the writer's CAS, but
		// needs no admission lease to observe its committed value.
		current, rev, err := r.Settings()
		if err != nil {
			return SettingsResult{}, err
		}
		if expected != rev {
			return SettingsResult{Status: "conflict", Settings: current, SettingsRevision: rev}, nil
		}
		if sameSettingsDraft(current, settings) && r.canValidateRepeatedSettings(current) {
			value, validationErr := r.validateSettingsSave(ctx, settings, current)
			if validationErr != nil {
				// A concurrent commit takes precedence over a validator's rejection.
				latest, revision, err := r.Settings()
				if err != nil {
					return SettingsResult{}, err
				}
				if revision != expected {
					return SettingsResult{Status: "conflict", Settings: latest, SettingsRevision: revision}, nil
				}
				return SettingsResult{}, validationErr
			}
			if same(current, value) {
				return r.persistSettingsSave(ctx, expected, value, true)
			}
			// A dynamic validator can turn a repeated draft into a real edit.
			// Use its single result only if the revision still matches under admission.
			validated = &value
		}
		unlock, err = r.configurationLock(ctx)
		if err != nil {
			return SettingsResult{}, err
		}
	}
	defer unlock()
	previous, revision, err := r.Settings()
	if err != nil {
		return SettingsResult{}, err
	}
	if expected != revision {
		return SettingsResult{Status: "conflict", Settings: previous, SettingsRevision: revision}, nil
	}
	if validated != nil {
		settings = *validated
	} else {
		settings, err = r.validateSettingsSave(ctx, settings, previous)
		if err != nil {
			return SettingsResult{}, err
		}
	}
	// Catalogs and native snapshot acquisition belong to configuration entry
	// and execution admission. This command only persists the edited choices.
	if preference := settings.Moku.HostHarnessPreference; preference != "auto" && preference != previous.Moku.HostHarnessPreference {
		if err := r.checkExecutionHarness(preference, plugin.ChiefHostRole); err != nil {
			return SettingsResult{}, err
		}
	}
	if previous.Moku.HostHarnessPreference != settings.Moku.HostHarnessPreference {
		release, changeErr := r.beginMokuHarnessChange(false)
		if changeErr != nil {
			return SettingsResult{}, changeErr
		}
		defer release()
	}
	return r.persistSettingsSave(ctx, expected, settings, false)
}

// Validators that read live capabilities keep their original admission ordering.
func (r *Runtime) canValidateRepeatedSettings(settings model.Settings) bool {
	if _, ok := r.config.Applications.(interface {
		ValidateSettings(context.Context, model.Settings) (model.Settings, error)
	}); !ok {
		return true
	}
	host, ok := r.config.Applications.(interface{ SettingsValidationUsesRuntime(model.Settings) bool })
	return ok && !host.SettingsValidationUsesRuntime(settings)
}

// The public command decodes embedded JSON objects before the runtime sees its
// draft. Key order alone must not turn the same choices into a queued edit.
func sameSettingsDraft(stored, draft model.Settings) bool {
	if same(stored, draft) {
		return true
	}
	left, leftErr := normalizeSettingsShell(stored)
	right, rightErr := normalizeSettingsShell(draft)
	return leftErr == nil && rightErr == nil && same(left, right)
}

func (r *Runtime) validateSettingsSave(ctx context.Context, settings, previous model.Settings) (model.Settings, error) {
	settings, err := normalizeSettingsShell(settings)
	if err != nil {
		return model.Settings{}, err
	}
	settings, err = r.retainExecutionProfiles(settings, previous)
	if err != nil {
		return model.Settings{}, err
	}
	knownPlugins := map[string]bool{}
	for _, p := range r.config.Plugins {
		knownPlugins[p.Key] = true
	}
	for key := range settings.PluginEnabled {
		if !knownPlugins[key] {
			return model.Settings{}, fmt.Errorf("unknown plugin preference: %s", key)
		}
	}
	if settings.Moku.HostHarnessPreference == "" {
		return model.Settings{}, errors.New("Chief host harness preference is required")
	}
	if p := settings.Moku.HostHarnessPreference; p != "auto" && r.config.Harnesses[p] == nil {
		return model.Settings{}, fmt.Errorf("unknown Chief harness: %s", p)
	}
	for _, id := range settings.Moku.TargetHarnessIDs {
		if h := r.config.Harnesses[id]; h == nil || !h.Descriptor().SupportsRole(plugin.AgentThreadRole) {
			return model.Settings{}, fmt.Errorf("invalid dispatch target: %s", id)
		}
	}
	for id, value := range settings.Harnesses {
		h := r.config.Harnesses[id]
		if h == nil {
			return model.Settings{}, fmt.Errorf("unknown harness setting: %s", id)
		}
		normalized, err := h.Settings().Normalize(value)
		if err != nil {
			return model.Settings{}, err
		}
		settings.Harnesses[id] = normalized
	}
	for id, h := range r.config.Harnesses {
		if _, ok := settings.Harnesses[id]; !ok {
			return model.Settings{}, fmt.Errorf("missing settings for harness: %s", id)
		}
		if value, ok := settings.Moku.ExecutionHarnesses[id]; ok {
			normalized, err := h.Settings().Normalize(value)
			if err != nil {
				return model.Settings{}, err
			}
			if !h.Descriptor().SupportsRole(plugin.ChiefHostRole) && !sameExecutionProfile(normalized, previous.Moku.ExecutionHarnesses[id]) {
				return model.Settings{}, fmt.Errorf("harness cannot host internal execution: %s", id)
			}
			settings.Moku.ExecutionHarnesses[id] = normalized
		}
	}
	for id := range settings.Moku.ExecutionHarnesses {
		if r.config.Harnesses[id] == nil {
			return model.Settings{}, fmt.Errorf("unknown execution harness: %s", id)
		}
	}
	if validator, ok := r.config.Applications.(interface {
		ValidateSettings(context.Context, model.Settings) (model.Settings, error)
	}); ok {
		validated, err := validator.ValidateSettings(ctx, settings)
		if err != nil {
			return model.Settings{}, err
		}
		settings = validated
	}
	if err := r.validateBackgroundProfiles(settings, previous); err != nil {
		return model.Settings{}, err
	}
	return settings, nil
}

func (r *Runtime) persistSettingsSave(ctx context.Context, expected int64, settings model.Settings, unchangedOnly bool) (SettingsResult, error) {
	var result SettingsResult
	_, err := r.config.Store.Update(ctx, func(tx *store.Tx) error {
		var current model.Settings
		var revision int64
		if _, err := tx.Get("settings", &current); err != nil {
			return err
		}
		if _, err := tx.Get("settings-revision", &revision); err != nil {
			return err
		}
		result = SettingsResult{Status: "conflict", SettingsRevision: revision, Settings: current}
		if revision != expected {
			return nil
		}
		if same(current, settings) {
			result.Status = "saved"
			return nil
		}
		if unchangedOnly {
			return nil
		}
		revision++
		if err := tx.Put("settings", settings); err != nil {
			return err
		}
		if err := tx.Put("settings-revision", revision); err != nil {
			return err
		}
		result = SettingsResult{Status: "saved", SettingsRevision: revision, Settings: settings}
		if bindings, ok := r.config.Applications.(interface{ BackgroundSettingsBindings() map[string]string }); ok {
			configured := bindings.BackgroundSettingsBindings()
			agentIDs := make([]string, 0, len(configured))
			for id := range configured {
				agentIDs = append(agentIDs, id)
			}
			sort.Strings(agentIDs)
			for _, agentID := range agentIDs {
				settingsID := configured[agentID]
				capability := backgroundCapability{settingsID: settingsID}
				beforeHarnesses, beforePreference, beforeErr := capability.effectiveSettings(current)
				afterHarnesses, afterPreference, afterErr := capability.effectiveSettings(settings)
				if err := errors.Join(beforeErr, afterErr); err != nil {
					return err
				}
				if beforePreference != afterPreference || !same(beforeHarnesses, afterHarnesses) {
					if err := r.appendEvent(tx, "settings.changed", store.Subject{Kind: "settings", ID: agentID, TypeID: agentID}, "user", map[string]any{}, nil); err != nil {
						return err
					}
				}
			}
		}
		return r.appendEvent(tx, "settings.changed", store.Subject{Kind: "settings", ID: "chief", TypeID: "settings"}, "user", map[string]any{"settingsRevision": revision}, nil)
	})
	if err == nil {
		if result.Status == "saved" {
			if host, ok := r.config.Applications.(interface{ RefreshBackgroundSettings() }); ok {
				host.RefreshBackgroundSettings()
			}
			r.Publish()
		}
	}
	return result, err
}

type ThreadSettingsResult struct {
	Status           string          `json:"status"`
	SettingsRevision int64           `json:"settingsRevision"`
	Settings         json.RawMessage `json:"settings"`
}

func (r *Runtime) UpdateThreadSettings(ctx context.Context, id, harnessID string, expected int64, change json.RawMessage) (ThreadSettingsResult, error) {
	result := ThreadSettingsResult{}
	if expected < 0 || expected > model.MaximumSafeInteger {
		return result, errors.New("invalid settings revision")
	}
	if err := r.begin(); err != nil {
		return result, err
	}
	defer r.operations.Done()
	lock := r.threadLock(id)
	lock.Lock()
	defer lock.Unlock()
	source, err := r.Thread(id)
	if err != nil {
		return result, err
	}
	result = ThreadSettingsResult{Status: "conflict", SettingsRevision: source.SettingsRevision, Settings: model.CloneRaw(source.Settings)}
	if source.HarnessID != harnessID {
		return result, errors.New("thread harness does not match")
	}
	if source.Moku || source.MokuHistory {
		return result, errors.New("Chief execution settings cannot be edited through a thread")
	}
	if source.SettingsRevision != expected {
		return result, nil
	}
	if source.PendingInput || source.Observation.LatestExecution != nil && !source.Observation.LatestExecution.Terminal() {
		return result, errors.New("cannot update settings during an active execution or input admission")
	}
	h, err := r.harness(source.HarnessID)
	if err != nil {
		return result, err
	}
	settings, _, err := r.Settings()
	if err != nil {
		return result, err
	}
	resolved, err := h.Settings().ApplyThreadUpdate(ctx, plugin.UpdateSettingsRequest{Current: source.Settings, Defaults: settings.Harnesses[harnessID], Update: change, HasContent: h.Settings().HasThreadContent(source.SessionState), Cwd: effectiveCwd(source)})
	if err != nil {
		return result, err
	}
	err = r.UpdateThread(ctx, id, func(t *model.ThreadRecord) error {
		if t.MokuHistory {
			return errors.New("Chief history is read-only")
		}
		if t.SettingsRevision != expected || !same(t.Settings, source.Settings) || t.HarnessID != source.HarnessID {
			result = ThreadSettingsResult{Status: "conflict", SettingsRevision: t.SettingsRevision, Settings: model.CloneRaw(t.Settings)}
			return errThreadSettingsConflict
		}
		if t.PendingInput || t.Observation.LatestExecution != nil && !t.Observation.LatestExecution.Terminal() {
			return errors.New("thread execution or input admission started while resolving settings")
		}
		if t.SettingsRevision == model.MaximumSafeInteger && !same(t.Settings, resolved) {
			return errors.New("thread settings revision exhausted")
		}
		result = ThreadSettingsResult{Status: "saved", SettingsRevision: t.SettingsRevision, Settings: model.CloneRaw(resolved)}
		if !same(t.Settings, resolved) {
			result.SettingsRevision++
		}
		t.Settings = resolved
		return nil
	})
	if errors.Is(err, errThreadSettingsConflict) {
		return result, nil
	}
	return result, err
}

var errThreadSettingsConflict = errors.New("thread settings revision conflict")

func (r *Runtime) SettingsPresentation(ctx context.Context, raw json.RawMessage) (result any, err error) {
	var request struct {
		Scope               string `json:"scope"`
		HarnessID           string `json:"harnessId,omitempty"`
		ThreadID            string `json:"threadId,omitempty"`
		ReadPublished       bool   `json:"readPublished,omitempty"`
		Refresh             bool   `json:"refresh,omitempty"`
		ExecutionOwner      string `json:"executionOwner,omitempty"`
		ApplicationSettings string `json:"applicationSettings,omitempty"`
		PreviewIndependent  bool   `json:"previewIndependent,omitempty"`
	}
	if err := model.Unmarshal(raw, &request); err != nil {
		return nil, err
	}
	if request.PreviewIndependent && (request.Scope != "global" || request.ApplicationSettings == "" || request.ExecutionOwner != "") {
		return nil, errors.New("independent preview requires a global application settings binding")
	}
	snapshotError := ""
	executionProfile := request.Scope == "global" && (request.ExecutionOwner == "moku" || request.ApplicationSettings != "")
	if executionProfile {
		if err := r.checkExecutionHarness(request.HarnessID, executionRole(request.ApplicationSettings)); err != nil {
			return nil, err
		}
	}
	if executionProfile && !request.PreviewIndependent {
		_, snapshotErr := r.EnsureExecutionSettings(ctx, request.HarnessID, request.ApplicationSettings)
		if err := snapshotErr; err != nil {
			if ctx.Err() != nil {
				return nil, ctx.Err()
			}
			snapshotError = err.Error()
		}
	}
	settings, _, err := r.Settings()
	if err != nil {
		return nil, err
	}
	cwd := r.config.DefaultCwd
	var threadSettings json.RawMessage
	var threadSource *model.ThreadRecord
	var observed *workspaces.Observation
	var h plugin.Harness
	switch request.Scope {
	case "thread":
		if request.HarnessID != "" || request.ExecutionOwner != "" || request.ApplicationSettings != "" {
			return nil, errors.New("invalid thread presentation fields")
		}
		t, err := r.Thread(request.ThreadID)
		if err != nil {
			return nil, err
		}
		request.HarnessID = t.HarnessID
		threadSource = &t
		if r.config.Workspaces != nil {
			observed, err = r.config.Workspaces.Observe(ctx, t, nil)
			if err != nil {
				return nil, err
			}
			defer r.config.Workspaces.ReleaseObservation(observed)
		}
		cwd = effectiveCwd(t)
		threadSettings = t.Settings
		h, err = r.harness(t.HarnessID)
		if err != nil {
			return nil, err
		}
	case "global":
		if request.ThreadID != "" {
			return nil, errors.New("global presentation has no threadId")
		}
		h = r.config.Harnesses[request.HarnessID]
		if h == nil {
			return nil, fmt.Errorf("unknown harness: %s", request.HarnessID)
		}
	default:
		return nil, errors.New("invalid harness settings scope")
	}
	selectSource := func(saved model.Settings) (json.RawMessage, string, error) {
		selected := saved.Harnesses[request.HarnessID]
		workspace := cwd
		var workspaceErr error
		if request.ExecutionOwner == "moku" {
			selected = saved.Moku.ExecutionHarnesses[request.HarnessID]
			workspace, workspaceErr = r.configurationCwd("")
			if workspaceErr != nil {
				return nil, "", workspaceErr
			}
		}
		if request.ApplicationSettings != "" {
			found := false
			for _, entry := range saved.PluginSettings {
				if entry.ID != request.ApplicationSettings {
					continue
				}
				var value backgroundSettings
				if err := model.Unmarshal(entry.Value, &value); err != nil {
					return nil, "", err
				}
				owner := request.ApplicationSettings
				switch value.Mode {
				case "inherit":
					selected = saved.Moku.ExecutionHarnesses[request.HarnessID]
					if !request.PreviewIndependent {
						owner = ""
					} else if value.Independent != nil {
						selected = value.Independent.Harnesses[request.HarnessID]
					}
				case "override":
					selected = value.Harnesses[request.HarnessID]
				default:
					return nil, "", errors.New("not an execution settings binding")
				}
				workspace, workspaceErr = r.configurationCwd(owner)
				if workspaceErr != nil {
					return nil, "", workspaceErr
				}
				found = true
			}
			if !found {
				return nil, "", errors.New("unknown application execution settings")
			}
		}
		if len(selected) == 0 {
			selected = h.DefaultSettings()
		}
		return selected, workspace, nil
	}
	harnessSettings, cwd, err := selectSource(settings)
	if err != nil {
		return nil, err
	}
	if request.PreviewIndependent {
		if err := os.MkdirAll(cwd, 0700); err != nil {
			return nil, err
		}
	}
	var value json.RawMessage
	if request.Scope == "global" && !executionProfile {
		if request.ReadPublished && !request.Refresh {
			value = r.dispatch.Read(request.HarnessID).Presentation
			if len(value) == 0 {
				return nil, errors.New("provider settings have not been published yet")
			}
		} else {
			value, err = r.RequestDispatchUpdate(ctx, request.HarnessID, request.Refresh)
		}
	} else {
		value, err = h.Settings().Presentation(ctx, plugin.SettingsPresentationRequest{
			Settings: harnessSettings, Cwd: cwd, ThreadSettings: threadSettings,
			Refresh: request.Refresh, ExecutionProfile: executionProfile,
		})
	}
	if err != nil {
		return nil, err
	}
	if threadSource != nil {
		current, e := r.Thread(threadSource.ID)
		if e != nil {
			return nil, e
		}
		if threadSource.SettingsRevision != current.SettingsRevision || !sameSettingsSource(*threadSource, current) {
			return nil, errors.New("thread settings source changed during presentation")
		}
		if r.config.Workspaces != nil {
			if _, e := r.config.Workspaces.Observe(ctx, current, observed); e != nil {
				return nil, e
			}
		}
	} else {
		latest, _, e := r.Settings()
		if e != nil {
			return nil, e
		}
		profile, workspace, e := selectSource(latest)
		if e != nil {
			return nil, e
		}
		if !sameExecutionProfile(profile, harnessSettings) || workspace != cwd {
			return nil, errors.New("settings source changed during presentation")
		}
	}
	output := map[string]any{"scope": request.Scope, "harnessId": request.HarnessID, "value": value}
	if snapshotError != "" {
		output["executionSnapshotError"] = snapshotError
	}
	if request.Scope == "thread" {
		output["threadId"] = request.ThreadID
		output["settingsRevision"] = threadSource.SettingsRevision
	}
	return output, nil
}

// Automatic discovery is independent per Harness and reuses the environment.
// Explicit recovery retains DetectInstallations, which refreshes the shell once.
func (r *Runtime) DetectInstallation(ctx context.Context, id string) (result plugin.Installation, err error) {
	h := r.config.Harnesses[id]
	if h == nil {
		return result, fmt.Errorf("unknown harness: %s", id)
	}
	return h.Detect(ctx, r.config.DefaultCwd)
}

func (r *Runtime) DetectInstallations(ctx context.Context) (map[string]any, error) {
	if r.config.RefreshEnvironment != nil {
		if err := r.config.RefreshEnvironment(ctx); err != nil {
			return nil, err
		}
	}
	result := map[string]any{}
	var mu sync.Mutex
	var workers sync.WaitGroup
	for id := range r.config.Harnesses {
		workers.Add(1)
		go func(id string) {
			defer workers.Done()
			value, err := r.DetectInstallation(ctx, id)
			mu.Lock()
			defer mu.Unlock()
			if err != nil {
				result[id] = map[string]string{"status": "error", "message": err.Error()}
			} else {
				result[id] = value
			}
		}(id)
	}
	workers.Wait()
	return result, ctx.Err()
}
func (r *Runtime) KnownDirectories(ctx context.Context) ([]model.KnownDirectory, error) {
	paths := []string{r.config.DefaultCwd}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	snapshot := r.config.Store.Snapshot()
	for _, id := range threadCatalogOrder(snapshot) {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		t, err := r.cachedThread(ctx, snapshot, id)
		if err != nil {
			return nil, err
		}
		paths = append(paths, t.Cwd)
	}
	policies := []plugin.DirectoryPolicy{}
	for _, h := range r.config.Harnesses {
		if source, ok := h.(plugin.WorkspaceDirectorySource); ok {
			found, policy, err := source.WorkspaceDirectories(ctx)
			if err != nil {
				return nil, err
			}
			paths = append(paths, found...)
			policies = append(policies, policy)
			continue
		}
		if d, ok := h.(plugin.WorkspaceDiscoverer); ok {
			found, e := d.DiscoverWorkspaceDirectories(ctx)
			if e == nil {
				paths = append(paths, found...)
			}
		}
		if p, ok := h.(plugin.WorkspacePolicy); ok {
			policy, e := p.WorkspaceDirectoryPolicy(ctx)
			if e != nil {
				return nil, e
			}
			policies = append(policies, policy)
		}
	}
	resolved := map[string]string{}
	resolve := func(path string) string {
		if canonical, ok := resolved[path]; ok {
			return canonical
		}
		canonical, err := filepath.EvalSymlinks(path)
		if err != nil {
			canonical = path
		}
		resolved[path] = canonical
		return canonical
	}
	excludedRoots := []string{r.config.DataDir}
	for _, policy := range policies {
		excludedRoots = append(excludedRoots, policy.ExcludedRoots...)
	}
	// Existing candidates use filesystem identity. Missing catalog paths
	// still use their saved spelling, so retain both forms of each root.
	for _, root := range excludedRoots {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		if canonical := resolve(root); canonical != root {
			excludedRoots = append(excludedRoots, canonical)
		}
	}
	seen := map[string]bool{}
	result := []model.KnownDirectory{}
	for _, path := range paths {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		if !filepath.IsAbs(path) || strings.ContainsRune(path, 0) {
			continue
		}
		path = filepath.Clean(path)
		canonical := resolve(path)
		if seen[canonical] {
			continue
		}
		seen[canonical] = true
		if slices.ContainsFunc(excludedRoots, func(root string) bool { return within(root, canonical) }) {
			continue
		}
		excluded := false
		for _, part := range strings.Split(canonical, string(filepath.Separator)) {
			if workspaces.ManagedStagingStem(part) != "" {
				excluded = true
			}
		}
		for _, p := range policies {
			if p.Excludes != nil && p.Excludes(canonical) {
				excluded = true
			}
		}
		if excluded {
			continue
		}
		result = append(result, model.KnownDirectory{Name: filepath.Base(path), Path: path})
	}
	sort.Slice(result, func(i, j int) bool {
		if result[i].Name == result[j].Name {
			return result[i].Path < result[j].Path
		}
		return result[i].Name < result[j].Name
	})
	return result, nil
}
func within(root, path string) bool {
	rel, err := filepath.Rel(root, path)
	return err == nil && rel != ".." && !strings.HasPrefix(rel, ".."+string(filepath.Separator)) && !filepath.IsAbs(rel)
}

func sameSettingsSource(a, b model.ThreadRecord) bool {
	if a.Cwd != b.Cwd || a.HarnessID != b.HarnessID || a.Moku != b.Moku || a.MokuHistory != b.MokuHistory || !bytes.Equal(a.Settings, b.Settings) || (a.Worktree == nil) != (b.Worktree == nil) {
		return false
	}
	return a.Worktree == nil || *a.Worktree == *b.Worktree
}
