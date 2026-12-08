package runtime

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"slices"
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/internal/core/store"
	"github.com/hupao-creator/Chief/internal/services/roleidentity"
)

type teamTargetOption struct {
	HarnessID string          `json:"harnessId"`
	Options   json.RawMessage `json:"options"`
}

type teamSuggestion struct {
	teamTargetOption
	Name      string   `json:"name"`
	WhenToUse string   `json:"whenToUse"`
	Sources   []string `json:"sources"`
}

type teamRecommendation struct {
	Status        string           `json:"status"`
	Roles         []teamSuggestion `json:"roles,omitempty"`
	FailedSources []string         `json:"failedSources,omitempty"`
}

func (r *Runtime) recommendTeam(ctx context.Context, raw json.RawMessage) (teamRecommendation, error) {
	var input struct {
		roleCompletionSelection
		Targets          []teamTargetOption `json:"targets"`
		TargetHarnessIDs *[]string          `json:"targetHarnessIds"`
	}
	if err := model.Unmarshal(raw, &input); err != nil {
		return teamRecommendation{}, err
	}
	ctx, cancelOperation := r.operationContext(ctx)
	defer cancelOperation()
	ctx, cancel := context.WithTimeout(ctx, 105*time.Second)
	defer cancel()
	settings, _, err := r.Settings()
	if err != nil {
		return teamRecommendation{}, err
	}
	if input.TargetHarnessIDs != nil {
		settings.Moku.TargetHarnessIDs = *input.TargetHarnessIDs
	}
	catalog := r.teamCatalog(ctx, settings, input.Targets)
	if len(catalog) == 0 {
		return teamRecommendation{Status: "noTargets"}, ctx.Err()
	}
	now := time.Now()
	tasks, since, failed, err := r.nativeTaskEvidence(ctx, settings, now)
	if err != nil {
		return teamRecommendation{}, err
	}
	response := teamRecommendation{Status: "noHistory", FailedSources: failed}
	if len(tasks) == 0 {
		return response, nil
	}
	options, fallback := r.teamChoices(ctx, settings, tasks, catalog, since, now)
	if fallback.HarnessID == "" {
		response.Status = "noRecentModels"
		return response, ctx.Err()
	}
	completion, promptSettings, err := r.roleCompletion(ctx, settings, input.roleCompletionSelection)
	if err != nil {
		return teamRecommendation{}, err
	}
	messages := make([]roleidentity.HistoryMessage, 0, len(tasks))
	for _, task := range tasks {
		messages = append(messages, roleidentity.HistoryMessage{Content: task.Text, Configuration: task.Configuration})
	}
	suggestions, err := roleidentity.RecommendTeam(ctx, completion, promptSettings, input.Language, messages)
	if err != nil {
		return teamRecommendation{}, err
	}
	response.Status = "noSuggestions"
	for _, suggestion := range suggestions {
		row := teamSuggestion{Name: suggestion.Name, WhenToUse: suggestion.WhenToUse}
		for _, number := range suggestion.Evidence {
			i := number - 1
			harness := tasks[i].Configuration.Harness
			if !slices.Contains(row.Sources, harness) {
				row.Sources = append(row.Sources, harness)
			}
			if row.HarnessID == "" && options[i].HarnessID != "" {
				row.teamTargetOption = options[i]
			}
		}
		if row.HarnessID == "" {
			row.teamTargetOption = fallback
		}
		response.Roles = append(response.Roles, row)
	}
	if len(response.Roles) > 0 {
		response.Status = "ready"
	}
	return response, nil
}

type teamRoute struct {
	harness string
	model.DispatchModel
}

func (r *Runtime) teamCatalog(ctx context.Context, settings model.Settings, requested []teamTargetOption) map[teamRoute][]teamTargetOption {
	var publication map[string][]model.DispatchModel
	if err := json.Unmarshal(r.DispatchOptions(settings.Moku.TargetHarnessIDs), &publication); err != nil {
		return nil
	}
	published := map[teamRoute]bool{}
	for id, choices := range publication {
		if r.config.DisabledHarnesses[id] == "" {
			for _, choice := range choices {
				published[teamRoute{id, choice}] = true
			}
		}
	}
	catalog := map[teamRoute][]teamTargetOption{}
	for _, option := range requested {
		var choice model.DispatchModel
		if json.Unmarshal(option.Options, &choice) == nil {
			key := teamRoute{option.HarnessID, choice}
			// Establish at least one admissible option before reading history.
			// Once it exists, defer further native validation to observed models.
			if published[key] && (len(catalog) > 0 || r.validTeamOption(ctx, settings, option)) {
				catalog[key] = append(catalog[key], option)
			}
		}
	}
	return catalog
}

func (r *Runtime) validTeamOption(ctx context.Context, settings model.Settings, option teamTargetOption) bool {
	settings.Moku.TaskRoles = []model.TaskRole{{HarnessID: option.HarnessID, Options: option.Options, WhenToUse: "Team recommendation"}}
	return r.validateTaskRoles(ctx, settings, model.Settings{}) == nil
}

// Routing stays local. Validate each observed model once against today's
// selectable options. The most used valid model covers citations with no match.
func (r *Runtime) teamChoices(ctx context.Context, settings model.Settings, tasks []plugin.NativeTask, catalog map[teamRoute][]teamTargetOption, since, now time.Time) ([]teamTargetOption, teamTargetOption) {
	type usage struct {
		option teamTargetOption
		count  int
		latest time.Time
	}
	usageByRoute := map[teamRoute]*usage{}
	var best *usage
	options := make([]teamTargetOption, len(tasks))
	for i, task := range tasks {
		config := task.Configuration
		if config.Model == "" || !task.UsedAt.After(since) || task.UsedAt.After(now) {
			continue
		}
		route := teamRoute{config.Harness, model.DispatchModel{Provider: config.Provider, Model: config.Model}}
		use := usageByRoute[route]
		if use == nil {
			use = &usage{}
			usageByRoute[route] = use
			for _, option := range catalog[route] {
				if r.validTeamOption(ctx, settings, option) {
					use.option = option
					break
				}
			}
		}
		if use.option.HarnessID == "" {
			continue
		}
		options[i] = use.option
		use.count++
		if task.UsedAt.After(use.latest) {
			use.latest = task.UsedAt
		}
		if best == nil || use.count > best.count || (use.count == best.count && use.latest.After(best.latest)) {
			best = use
		}
	}
	if best == nil {
		return options, teamTargetOption{}
	}
	return options, best.option
}

func (r *Runtime) nativeTaskEvidence(ctx context.Context, settings model.Settings, now time.Time) ([]plugin.NativeTask, time.Time, []string, error) {
	snapshot := r.config.Store.Snapshot()
	owned := map[string]bool{}
	remember := func(record model.SessionRecord) {
		if source, ok := r.config.Harnesses[record.HarnessID].(plugin.NativeTaskHistory); ok {
			for _, nativeID := range source.NativeHistoryIdentities(record.SessionState) {
				if nativeID != "" {
					owned[nativeHistoryKey(record.HarnessID, nativeID)] = true
				}
			}
		}
	}
	// Existing profiles may predate provenance records. Use only the native
	// identity from retained ordinary, Chief and private records as exclusions.
	for _, key := range snapshot.Keys("thread:") {
		var record model.SessionRecord
		if _, err := snapshot.Get(key, &record); err != nil {
			return nil, time.Time{}, nil, err
		}
		remember(record)
	}
	for _, key := range snapshot.Keys("private-session:") {
		var session struct{ Record model.SessionRecord }
		if _, err := snapshot.Get(key, &session); err != nil {
			return nil, time.Time{}, nil, err
		}
		remember(session.Record)
	}

	ids := r.harnessIDs()
	pending := map[string]time.Time{}
	for _, id := range ids {
		if _, ok := r.config.Harnesses[id].(plugin.NativeTaskHistory); ok && r.config.DisabledHarnesses[id] == "" {
			pending[id] = now
		}
	}
	const week = 7 * 24 * time.Hour
	var tasks []plugin.NativeTask
	var failed []string
	since := now
	for through := now; ; {
		after := through.Add(-week)
		bySource := r.readTeamHistoryWeek(ctx, settings, pending, owned, after, through)
		if err := ctx.Err(); err != nil {
			return nil, time.Time{}, nil, err
		}
		var batch []plugin.NativeTask
		for _, id := range ids {
			result, read := bySource[id]
			if !read {
				continue
			}
			if result.err != nil && !slices.Contains(failed, id) {
				failed = append(failed, id)
			}
			if result.earlier.IsZero() {
				delete(pending, id)
			} else {
				pending[id] = result.earlier
			}
			for _, task := range result.tasks {
				if task.SentAt.After(after) && !task.SentAt.After(through) {
					task.Configuration.Harness = id
					batch = append(batch, task)
				}
			}
		}
		slices.SortStableFunc(batch, func(a, b plugin.NativeTask) int { return b.SentAt.Compare(a.SentAt) })
		if len(batch) != 0 {
			since = after
		}
		tasks = append(tasks, batch[:min(len(batch), plugin.NativeHistorySampleSize-len(tasks))]...)
		if len(tasks) == plugin.NativeHistorySampleSize || len(pending) == 0 {
			return tasks, since, failed, nil
		}
		// Skip empty weeks only when every remaining source's newest
		// earlier observation already falls beyond them.
		var newest time.Time
		for _, at := range pending {
			if at.After(newest) {
				newest = at
			}
		}
		through = through.Add(-week * (through.Sub(newest) / week))
	}
}

type teamHistoryPage struct {
	id      string
	tasks   []plugin.NativeTask
	earlier time.Time
	err     error
}

func (r *Runtime) readTeamHistoryWeek(ctx context.Context, settings model.Settings, pending map[string]time.Time, owned map[string]bool, after, through time.Time) map[string]teamHistoryPage {
	results := make(chan teamHistoryPage, len(pending))
	count := 0
	for id, latest := range pending {
		if !latest.After(after) {
			continue
		}
		count++
		go func() {
			sampleCtx, cancel := context.WithTimeout(ctx, 22*time.Second)
			defer cancel()
			window := plugin.NativeHistoryWindow{After: after, Through: through}
			source := r.config.Harnesses[id].(plugin.NativeTaskHistory)
			rows, err := source.SampleNativeTasks(sampleCtx, plugin.NativeHistoryRequest{
				Cwd: r.config.DefaultCwd, Settings: settings.Harnesses[id], Window: &window, Owned: func(nativeID string) bool {
					key := nativeHistoryKey(id, nativeID)
					return owned[key] || r.config.Store.Snapshot().Has(key)
				},
			})
			results <- teamHistoryPage{id: id, tasks: rows, earlier: window.LatestEarlier, err: err}
		}()
	}
	bySource := map[string]teamHistoryPage{}
	for range count {
		result := <-results
		bySource[result.id] = result
	}
	return bySource
}

func nativeHistoryKey(harness, id string) string {
	return fmt.Sprintf("native-history-owned:%s:%x", harness, sha256.Sum256([]byte(id)))
}

func (r *Runtime) rememberNativeHistoryOwner(tx *store.Tx, record model.SessionRecord) error {
	source, ok := r.config.Harnesses[record.HarnessID].(plugin.NativeTaskHistory)
	if !ok {
		return nil
	}
	for _, id := range source.NativeHistoryIdentities(record.SessionState) {
		if id == "" {
			continue
		}
		key := nativeHistoryKey(record.HarnessID, id)
		var registered bool
		ok, err := tx.Get(key, &registered)
		if err != nil {
			return err
		}
		if !ok {
			if err := tx.Put(key, true); err != nil {
				return err
			}
		}
	}
	return nil
}
