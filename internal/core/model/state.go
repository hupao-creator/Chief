package model

import (
	"bytes"
	"encoding/json"
	"slices"
)

type DispatchModel struct {
	Provider string `json:"provider,omitempty"`
	Model    string `json:"model"`
}

type TaskRole struct {
	ID           string          `json:"id"`
	Name         string          `json:"name"`
	WhenToUse    string          `json:"whenToUse"`
	HarnessID    string          `json:"harnessId"`
	Options      json.RawMessage `json:"options"`
	Instructions string          `json:"instructions,omitempty"`
}

type MokuSettings struct {
	ModelAllowlists       map[string][]DispatchModel `json:"modelAllowlists,omitzero"`
	TaskRoles             []TaskRole                 `json:"taskRoles,omitzero"`
	HostHarnessPreference string                     `json:"hostHarnessPreference"`
	ExecutionHarnesses    map[string]json.RawMessage `json:"executionHarnesses"`
	TargetHarnessIDs      []string                   `json:"targetHarnessIds"`
	RoutingPreset         string                     `json:"routingPreset,omitempty"`
	RoutingGuidance       *string                    `json:"routingGuidance"`
}

// A missing policy leaves native model selection unrestricted. An explicitly
// empty list excludes every model for this Harness.
func (s MokuSettings) AllowsDispatchModel(harnessID string, candidate DispatchModel) bool {
	allowed, restricted := s.ModelAllowlists[harnessID]
	return !restricted || slices.Contains(allowed, candidate)
}

func (s MokuSettings) TaskRoleByID(id string) (TaskRole, bool) {
	for _, role := range s.TaskRoles {
		if role.ID == id {
			return role, true
		}
	}
	return TaskRole{}, false
}

// Role options are canonical JSON after settings admission.
func (r TaskRole) Equal(other TaskRole) bool {
	return r.ID == other.ID && r.Name == other.Name && r.WhenToUse == other.WhenToUse &&
		r.HarnessID == other.HarnessID && bytes.Equal(r.Options, other.Options) &&
		r.Instructions == other.Instructions
}

type PluginSettings struct {
	ID            string          `json:"id"`
	SchemaVersion int             `json:"schemaVersion"`
	Value         json.RawMessage `json:"value"`
}
type Settings struct {
	Moku           MokuSettings               `json:"moku"`
	Harnesses      map[string]json.RawMessage `json:"harnesses"`
	PluginSettings []PluginSettings           `json:"pluginSettings"`
	PluginEnabled  map[string]bool            `json:"pluginEnabled,omitempty"`
}

func DefaultSettings(harnessIDs []string) Settings {
	harnesses := make(map[string]json.RawMessage, len(harnessIDs))
	for _, id := range harnessIDs {
		harnesses[id] = json.RawMessage(`{}`)
	}
	return Settings{Moku: MokuSettings{HostHarnessPreference: "auto", ExecutionHarnesses: map[string]json.RawMessage{}, TargetHarnessIDs: append([]string{}, harnessIDs...)}, Harnesses: harnesses, PluginSettings: []PluginSettings{}}
}

type RuntimePlugin struct {
	Key               string   `json:"key"`
	Enabled           bool     `json:"enabled"`
	UnavailableReason string   `json:"unavailableReason,omitempty"`
	HarnessRoles      []string `json:"harnessRoles,omitempty"`
}
type MokuExecution struct {
	ThreadID    string `json:"threadId"`
	ExecutionID string `json:"executionId"`
	Status      string `json:"status"`
	StartedAt   int64  `json:"startedAt"`
}
type AgentRun struct {
	AgentID     string `json:"agentId"`
	Scope       string `json:"scope,omitempty"`
	ScopeLabel  string `json:"scopeLabel,omitempty"`
	ExecutionID string `json:"executionId"`
	StartedAt   int64  `json:"startedAt"`
}
type AppState struct {
	DispatchPresentationVersions map[string]string   `json:"dispatchPresentationVersions,omitempty"`
	Revision                     int64               `json:"revision"`
	DefaultCwd                   string              `json:"defaultCwd"`
	Threads                      []ThreadRecord      `json:"threads"`
	Executions                   []MokuExecution     `json:"executions"`
	AgentRuns                    []AgentRun          `json:"agentRuns,omitempty"`
	ApplicationThreads           []ApplicationThread `json:"applicationThreads"`
	TagRedirects                 map[string]*string  `json:"tagRedirects,omitempty"`
	Settings                     Settings            `json:"settings"`
	SettingsRevision             int64               `json:"settingsRevision"`
	Plugins                      []RuntimePlugin     `json:"plugins,omitempty"`
}
type CollectionPatch[T any] struct {
	Upserts    []T       `json:"upserts"`
	RemovedIDs []string  `json:"removedIds"`
	Order      *[]string `json:"order,omitempty"`
}
type RuntimeActivity struct {
	ThreadID  string          `json:"threadId"`
	HarnessID string          `json:"harnessId"`
	Activity  HarnessActivity `json:"activity"`
}

// Pointer replacement fields distinguish an omitted field from an empty array
// or map, which clears that part of the client's previous state.
type StateMutation struct {
	DispatchPresentationVersions *map[string]string                  `json:"dispatchPresentationVersions,omitempty"`
	Type                         string                              `json:"type"`
	BaseRevision                 int64                               `json:"baseRevision"`
	Revision                     int64                               `json:"revision"`
	Threads                      *CollectionPatch[ThreadRecord]      `json:"threads,omitempty"`
	ApplicationThreads           *CollectionPatch[ApplicationThread] `json:"applicationThreads,omitempty"`
	DefaultCwd                   *string                             `json:"defaultCwd,omitempty"`
	Executions                   *[]MokuExecution                    `json:"executions,omitempty"`
	AgentRuns                    *[]AgentRun                         `json:"agentRuns,omitempty"`
	TagRedirects                 *map[string]*string                 `json:"tagRedirects,omitempty"`
	Settings                     *Settings                           `json:"settings,omitempty"`
	SettingsRevision             *int64                              `json:"settingsRevision,omitempty"`
	Plugins                      *[]RuntimePlugin                    `json:"plugins,omitempty"`
	Activities                   []RuntimeActivity                   `json:"activities,omitempty"`
}
type RendererScope struct {
	Kind string `json:"kind"`
	Key  string `json:"key,omitempty"`
}
