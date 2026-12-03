package runtime

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"slices"
	"sort"
	"strings"
	"time"
	"unicode/utf16"

	"golang.org/x/text/cases"
	"golang.org/x/text/language"
	"golang.org/x/text/unicode/norm"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/internal/core/store"
	"github.com/hupao-creator/Chief/internal/platform/diagnostics"
	"github.com/hupao-creator/Chief/internal/services/directorytag"
	"github.com/hupao-creator/Chief/internal/services/taglabel"
)

const (
	maxScopeTags       = 5
	maxBatchAssignment = 100
)

type tagDefinition struct {
	ID          string `json:"id"`
	Emoji       string `json:"emoji"`
	Name        string `json:"name"`
	Description string `json:"description"`
}
type tagsSnapshotCapability struct {
	runtime  *Runtime
	snapshot store.Snapshot
	issue    func(string, int64) (plugin.MutationScope, error)
}

func (c tagsSnapshotCapability) Scope() (plugin.MutationScope, error) {
	if c.issue == nil {
		return plugin.MutationScope{}, errors.New("snapshot cannot issue mutation scopes")
	}
	return c.issue("semantic-tags", int64(c.snapshot.Revision()))
}
func (c tagsSnapshotCapability) ReadThreadTags(ref model.ThreadRef) (model.TagProjection, error) {
	if ref.TypeID == "agent" {
		t, err := (taskSnapshotCapability{runtime: c.runtime, snapshot: c.snapshot, issue: c.issue}).record(ref)
		if err != nil {
			return model.TagProjection{}, err
		}
		if t == nil {
			return model.TagProjection{}, errors.New("unknown ordinary task")
		}
		return threadTags(*t), nil
	}
	if app, ok := c.runtime.config.Applications.(interface {
		ReadThreadTags(store.Snapshot, model.ThreadRef) (model.TagProjection, error)
	}); ok {
		return app.ReadThreadTags(c.snapshot, ref)
	}
	return model.TagProjection{}, errors.New("application thread tags unavailable")
}

type tagsReadCapability struct {
	runtime *Runtime
	scope   string
}

func (c tagsReadCapability) scopeID() string { return tagScope(c.scope) }

func (c tagsReadCapability) CaptureList(ctx context.Context) ([]plugin.SemanticTagSummary, error) {
	pool, _, err := readTags(c.runtime.config.Store.Snapshot(), c.scopeID())
	if err != nil {
		return nil, err
	}
	result := []plugin.SemanticTagSummary{}
	for _, tag := range pool {
		usage, err := c.CaptureUsage(ctx, tag.Name)
		if err != nil {
			return nil, err
		}
		byType := map[string]*plugin.TagTypeUsageCount{}
		for _, thread := range usage.Threads {
			entry := byType[thread.Ref.TypeID]
			if entry == nil {
				entry = &plugin.TagTypeUsageCount{TypeID: thread.Ref.TypeID}
				byType[thread.Ref.TypeID] = entry
			}
			entry.Total++
			if thread.Archived {
				entry.Archived++
			}
		}
		counts := []plugin.TagTypeUsageCount{}
		for _, value := range byType {
			counts = append(counts, *value)
		}
		sort.Slice(counts, func(i, j int) bool { return counts[i].TypeID < counts[j].TypeID })
		result = append(result, plugin.SemanticTagSummary{Emoji: tag.Emoji, Name: tag.Name, Description: tag.Description, Usage: counts})
	}
	return result, nil
}
func (c tagsReadCapability) CaptureUsage(ctx context.Context, name string) (plugin.SemanticTagUsage, error) {
	pool, redirects, err := readTags(c.runtime.config.Store.Snapshot(), c.scopeID())
	if err != nil {
		return plugin.SemanticTagUsage{}, err
	}
	canonical := resolveTag(pool, redirects, name)
	result := plugin.SemanticTagUsage{CanonicalName: canonical, Threads: []plugin.SemanticTagThread{}}
	if canonical == nil {
		return result, nil
	}
	tasks, err := (taskReadCapability{runtime: c.runtime, binding: plugin.ScopeBinding{Kind: plugin.GlobalScope}}).CaptureList(ctx, false)
	if err != nil {
		return result, err
	}
	for _, t := range tasks {
		if directorytag.Scope(t.Cwd) != c.scopeID() {
			continue
		}
		for _, tag := range t.Tags.SemanticTags {
			if member := resolveTag(pool, redirects, tag); member != nil && *member == *canonical {
				result.Threads = append(result.Threads, plugin.SemanticTagThread{Ref: t.Ref, Title: t.Title, Tags: t.Tags, Archived: t.Archived})
				break
			}
		}
	}
	return result, nil
}

type tagsWriteCapability struct {
	settingsID string
	runtime    *Runtime
	source     string
	scope      string
}

func (c tagsWriteCapability) scopeID() string { return tagScope(c.scope) }

// RefreshApplicationDirectoryTags recomputes derived labels before background
// participants start. Keep each application's semantic names unchanged.
func (r *Runtime) RefreshApplicationDirectoryTags(ctx context.Context) error {
	if err := r.begin(); err != nil {
		return err
	}
	defer r.operations.Done()
	ctx, cancel := r.operationContext(ctx)
	defer cancel()
	_, err := r.config.Store.Update(ctx, r.refreshApplicationTagSources)
	return err
}

// Refresh all source identities together: an omitted source means deleted to
// application projections, so a one-thread delta would erase unrelated labels.
func (r *Runtime) refreshApplicationTagSources(tx *store.Tx) error {
	r.mu.Lock()
	applications, ok := r.config.Applications.(interface {
		ApplySemanticTags(*store.Tx, plugin.SemanticTagEffect) error
	})
	r.mu.Unlock()
	if !ok {
		return nil
	}
	threads, err := r.tagThreads.selectRows(tx.Snapshot(), "")
	if err != nil {
		return err
	}
	sources := make([]plugin.ThreadTagSnapshot, 0, len(threads))
	for _, thread := range threads {
		sources = append(sources, plugin.ThreadTagSnapshot{Thread: thread.ref(), Tags: thread.projection()})
	}
	return applications.ApplySemanticTags(tx, plugin.SemanticTagEffect{SourceThreads: sources})
}

func (c tagsWriteCapability) EnsureInventory(ctx context.Context) error {
	r := c.runtime
	scope := c.scopeID()
	_, err := r.config.Store.Update(ctx, func(tx *store.Tx) error {
		if err := requireBackgroundExecution(tx.Snapshot(), c.settingsID); err != nil {
			return err
		}
		if tx.Has(tagInventoryKey(scope)) {
			return nil
		}
		threads, err := r.tagThreads.selectRows(tx.Snapshot(), scope)
		if err != nil {
			return err
		}
		for _, thread := range threads {
			if thread.Archived {
				continue
			}
			if err := r.appendEvent(tx, "thread.inventory", store.Subject{Kind: "thread", ID: thread.ID, TypeID: "agent"}, c.source, map[string]any{"title": thread.Title}, nil); err != nil {
				return err
			}
		}
		return tx.Put(tagInventoryKey(scope), true)
	})
	return err
}
func (c tagsWriteCapability) Execute(ctx context.Context, operation plugin.SemanticTagOperation, options plugin.BackgroundWriteOptions) (json.RawMessage, error) {
	return c.execute(ctx, options, func(tx *store.Tx) (any, error) { return c.apply(tx, operation) })
}

func (c tagsWriteCapability) execute(ctx context.Context, options plugin.BackgroundWriteOptions, effect func(*store.Tx) (any, error)) (_ json.RawMessage, returned error) {
	ctx = diagnostics.EnsureTrace(ctx)
	diagnostics.Event(ctx, "tags.mutation", "checking_scope")
	defer func() { diagnostics.End(ctx, "tags.mutation", returned) }()
	r := c.runtime
	var output json.RawMessage
	_, err := r.config.Store.Update(ctx, func(tx *store.Tx) error {
		if err := requireBackgroundExecution(tx.Snapshot(), c.settingsID); err != nil {
			return err
		}
		if options.Batch.BatchID != "" {
			raw, err := tx.ApplyReceipt(store.Receipt{ConsumerID: options.Batch.ConsumerID, BatchID: options.Batch.BatchID, Key: options.Batch.InvocationID}, effect)
			output = raw
			return err
		}
		if options.RequestID == "" {
			return errors.New("tag operation requestId is required")
		}
		key := "tag-receipt:" + c.source + ":" + c.scopeID() + ":" + options.RequestID
		if raw, ok := tx.Raw(key); ok {
			output = raw
			return nil
		}
		value, err := effect(tx)
		if err != nil {
			return err
		}
		output, err = json.Marshal(value)
		if err != nil {
			return err
		}
		return tx.PutRaw(key, output)
	})
	return output, err
}
func (c tagsWriteCapability) apply(tx *store.Tx, op plugin.SemanticTagOperation) (any, error) {
	scope := c.scopeID()
	pool, redirects, err := readTags(tx.Snapshot(), scope)
	if err != nil {
		return nil, err
	}
	previous := slices.Clone(pool)
	previousRedirects := maps.Clone(redirects)
	known := func(name string) (tagDefinition, error) {
		if tag, ok := lookupTag(pool, redirects, name); ok {
			return tag, nil
		}
		return tagDefinition{}, fmt.Errorf("semantic tag is missing or ambiguous: %s", name)
	}
	var result any
	assignments := []plugin.SemanticTagAssignment{}
	switch op.Kind {
	case "create", "create-many":
		definitions := op.Definitions
		if op.Kind == "create" {
			if op.Emoji == nil {
				return nil, errors.New("tag creation requires emoji")
			}
			definitions = []plugin.SemanticTagInput{{Name: op.Name, Emoji: *op.Emoji}}
		}
		if len(definitions) == 0 || len(definitions) > maxScopeTags {
			return nil, errors.New("invalid tag creation count")
		}
		created := []tagDefinition{}
		for _, definition := range definitions {
			if definition.Emoji == "" {
				return nil, errors.New("tag creation requires emoji")
			}
			name, err := normalizeTag(definition.Name, 32, false)
			if err != nil {
				return nil, err
			}
			if current, count := matchTagKey(pool, name); count > 1 {
				return nil, ambiguousTag(name)
			} else if count == 1 {
				created = append(created, current)
				continue
			}
			description := name
			if op.Description != nil {
				description, err = normalizeTag(*op.Description, 120, true)
				if err != nil {
					return nil, err
				}
			}
			id, err := newID()
			if err != nil {
				return nil, err
			}
			entry := tagDefinition{ID: id, Name: name, Description: description, Emoji: taglabel.Emoji(definition.Emoji)}
			reuseTagName(pool, redirects, name)
			pool = append(pool, entry)
			created = append(created, entry)
		}
		if op.Kind == "create" {
			result = created[0]
		} else {
			result = created
		}
	case "update":
		current, err := known(op.Name)
		if err != nil {
			return nil, err
		}
		name := current.Name
		description := current.Description
		emoji := current.Emoji
		if op.Emoji != nil {
			if *op.Emoji == "" {
				return nil, errors.New("tag emoji must not be empty")
			}
			emoji = taglabel.Emoji(*op.Emoji)
		}
		if op.NewName != "" {
			name, err = normalizeTag(op.NewName, 32, false)
			if err != nil {
				return nil, err
			}
		}
		if op.Description != nil {
			description, err = normalizeTag(*op.Description, 120, true)
			if err != nil {
				return nil, err
			}
		}
		if op.NewName == "" && op.Description == nil && op.Emoji == nil {
			return nil, errors.New("tag update requires name, description or emoji")
		}
		if op.NewName != "" && name != current.Name {
			if _, count := matchTagKey(pool, current.Name); count > 1 {
				return nil, ambiguousTag(current.Name)
			}
		}
		if tagKey(name) != tagKey(current.Name) {
			if _, count := matchTagKey(pool, name); count != 0 {
				return nil, errors.New("rename target already exists; use merge")
			}
		}
		if name != current.Name {
			reuseTagName(pool, redirects, name)
			redirectTagName(redirects, current.Name, &name)
		}
		for i := range pool {
			if pool[i].ID == current.ID {
				pool[i] = tagDefinition{ID: current.ID, Name: name, Description: description, Emoji: emoji}
			}
		}
		result = tagDefinition{ID: current.ID, Name: name, Description: description, Emoji: emoji}
	case "delete":
		canonical := resolveTag(pool, redirects, op.Name)
		if canonical == nil {
			if _, count := matchTagKey(pool, op.Name); count > 1 {
				return nil, ambiguousTag(op.Name)
			}
			return map[string]any{"name": op.Name, "deleted": true}, nil
		}
		current, err := known(op.Name)
		if err != nil {
			return nil, err
		}
		if _, count := matchTagKey(pool, current.Name); count > 1 {
			return nil, ambiguousTag(current.Name)
		}
		used, err := c.tagUsage(tx, scope, current.Name, pool, redirects)
		if err != nil {
			return nil, err
		}
		if used > 0 {
			return nil, fmt.Errorf("tag is in use by %d thread(s); use merge", used)
		}
		redirectTagName(redirects, current.Name, nil)
		next := []tagDefinition{}
		for _, tag := range pool {
			if tag.ID != current.ID {
				next = append(next, tag)
			}
		}
		pool = next
		result = map[string]any{"name": current.Name, "deleted": true}
	case "merge":
		if len(op.Names) == 0 || len(op.Names) > 100 {
			return nil, errors.New("invalid merge source count")
		}
		if op.Emoji == nil || *op.Emoji == "" {
			return nil, errors.New("tag merge requires emoji")
		}
		// Resolve the supplied spelling before normalizing a newly created
		// label. A saved BOM redirect can point to a different live ID.
		canonical := resolveTag(pool, redirects, op.Target)
		if canonical == nil {
			return nil, errors.New("merge target is retired or ambiguous")
		}
		targetName := *canonical
		if _, count := matchTagKey(pool, targetName); count > 1 {
			return nil, ambiguousTag(targetName)
		}
		sources := []tagDefinition{}
		for _, name := range op.Names {
			tag, err := known(name)
			if err != nil {
				return nil, err
			}
			if _, count := matchTagKey(pool, tag.Name); count > 1 {
				return nil, ambiguousTag(tag.Name)
			}
			sources = append(sources, tag)
		}
		if !hasTag(pool, targetName) {
			targetName, err = normalizeTag(targetName, 32, false)
			if err != nil {
				return nil, err
			}
			id, err := newID()
			if err != nil {
				return nil, err
			}
			reuseTagName(pool, redirects, targetName)
			pool = append(pool, tagDefinition{ID: id, Name: targetName, Description: targetName, Emoji: taglabel.Emoji(*op.Emoji)})
		}
		merged := []string{}
		for _, source := range sources {
			if tagKey(source.Name) == tagKey(targetName) {
				continue
			}
			redirectTagName(redirects, source.Name, &targetName)
			merged = append(merged, tagKey(source.Name))
		}
		next := []tagDefinition{}
		for _, tag := range pool {
			if contains(merged, tagKey(tag.Name)) {
				continue
			}
			if tagKey(tag.Name) == tagKey(targetName) {
				tag.Emoji = taglabel.Emoji(*op.Emoji)
			}
			if tagKey(tag.Name) == tagKey(targetName) && op.Description != nil {
				tag.Description, err = normalizeTag(*op.Description, 120, true)
				if err != nil {
					return nil, err
				}
			}
			next = append(next, tag)
		}
		pool = next
		result = map[string]any{"name": targetName, "merged": merged}
	case "assign", "assign-many":
		entries := op.Assignments
		if op.Kind == "assign" {
			if op.Thread == nil {
				return nil, errors.New("tag assignment requires a thread")
			}
			entries = []plugin.SemanticTagAssignment{{Thread: *op.Thread, Tags: op.Tags}}
		}
		if len(entries) == 0 || len(entries) > maxBatchAssignment {
			return nil, errors.New("invalid tag assignment count")
		}
		seen := map[model.ThreadRef]bool{}
		for _, entry := range entries {
			if seen[entry.Thread] {
				return nil, errors.New("duplicate thread in tag assignment batch")
			}
			seen[entry.Thread] = true
			if _, err := c.classifiable(tx, entry.Thread); err != nil {
				return nil, err
			}
			if len(entry.Tags) != 1 {
				return nil, errors.New("each thread must have exactly one tag")
			}
			tag, err := known(entry.Tags[0])
			if err != nil {
				return nil, err
			}
			assignments = append(assignments, plugin.SemanticTagAssignment{Thread: entry.Thread, Tags: []string{tag.Name}})
		}
		if op.Kind == "assign" {
			result = map[string]any{"thread": assignments[0].Thread, "tags": assignments[0].Tags}
		} else {
			result = map[string]any{"assignments": assignments}
		}
	default:
		return nil, errors.New("unknown semantic tag operation")
	}
	if err := c.commit(tx, previous, pool, previousRedirects, redirects, assignments); err != nil {
		return nil, err
	}
	return result, nil
}

// Pool, memberships and affected Report sources share one store transaction.
func (c tagsWriteCapability) commit(tx *store.Tx, previous, pool []tagDefinition, previousRedirects, redirects map[string]*string, assignments []plugin.SemanticTagAssignment) error {
	if occupiedTagSlots(pool) > maxScopeTags {
		return fmt.Errorf("tag pool is full: %s", tagNames(pool))
	}
	scope := c.scopeID()
	edits := tagEdits(previous, pool, redirects)
	assigned := map[model.ThreadRef][]string{}
	for _, entry := range assignments {
		assigned[entry.Thread] = append([]string{}, entry.Tags...)
	}
	var sources []plugin.ThreadTagSnapshot
	if len(edits) > 0 || len(assigned) > 0 {
		rows, err := c.runtime.tagThreads.selectRows(tx.Snapshot(), scope)
		if err != nil {
			return err
		}
		for _, row := range rows {
			if row.Archived {
				continue
			}
			tags := assigned[row.ref()]
			var emojis map[string]string
			if tags == nil {
				tags, emojis = projectTagEdits(row, previous, previousRedirects, edits)
			} else {
				emojis = tagEmojis(pool, tags)
			}
			if same(tags, row.Tags) && same(emojis, row.TagEmojis) {
				continue
			}
			var thread model.ThreadRecord
			found, err := tx.Get("thread:"+row.ID, &thread)
			if err != nil {
				return err
			}
			if !found {
				return errors.New("tag member disappeared from transaction")
			}
			before := thread
			thread.SetSemanticTags(tags, emojis)
			thread.Revision++
			thread.UpdatedAt = max(thread.UpdatedAt, time.Now().UnixMilli())
			if err := tx.Put("thread:"+row.ID, thread); err != nil {
				return err
			}
			if err := c.runtime.threadEvents(tx, &before, &thread); err != nil {
				return err
			}
			sources = append(sources, plugin.ThreadTagSnapshot{Thread: row.ref(), Tags: threadTags(thread)})
		}
	}
	if err := storeTagPool(tx, scope, previous, pool); err != nil {
		return err
	}
	if err := tx.Put(tagRedirectKey(scope), redirects); err != nil {
		return err
	}
	return c.runtime.applyTagSourceChanges(tx, sources, nil)
}

func (r *Runtime) applyTagSourceChanges(tx *store.Tx, sources []plugin.ThreadTagSnapshot, removed []model.ThreadRef) error {
	if len(sources) == 0 && len(removed) == 0 {
		return nil
	}
	r.mu.Lock()
	applications, ok := r.config.Applications.(interface {
		ApplySemanticTags(*store.Tx, plugin.SemanticTagEffect) error
	})
	r.mu.Unlock()
	if !ok {
		return nil
	}
	return applications.ApplySemanticTags(tx, plugin.SemanticTagEffect{Partial: true, SourceThreads: sources, Removed: removed})
}

func (c tagsWriteCapability) classifiable(tx *store.Tx, ref model.ThreadRef) (*model.ThreadRecord, error) {
	if ref.TypeID != "agent" {
		return nil, errors.New("only ordinary threads can be classified")
	}
	var thread model.ThreadRecord
	ok, err := tx.Get("thread:"+ref.ThreadID, &thread)
	if err != nil {
		return nil, err
	}
	if !ok || thread.Moku || thread.MokuHistory || archived(&thread) {
		return nil, errors.New("thread cannot be classified")
	}
	if directorytag.Scope(thread.Cwd) != c.scopeID() {
		return nil, errors.New("thread belongs to a different tag scope")
	}
	return &thread, nil
}

func tagScope(scope string) string {
	if scope == "" {
		return directorytag.InboxScope
	}
	return scope
}
func tagPoolKey(scope string) string     { return "semantic-tags:" + tagScope(scope) }
func tagRedirectKey(scope string) string { return "tag-redirects:" + tagScope(scope) }
func tagInventoryKey(scope string) string {
	return "tag-inventory-initialized:" + tagScope(scope)
}
func readTags(snapshot store.Snapshot, scope string) ([]tagDefinition, map[string]*string, error) {
	pool := []tagDefinition{}
	redirects := map[string]*string{}
	if _, err := snapshot.Get(tagPoolKey(scope), &pool); err != nil {
		return nil, nil, err
	}
	if _, err := snapshot.Get(tagRedirectKey(scope), &redirects); err != nil {
		return nil, nil, err
	}
	if redirects == nil {
		redirects = map[string]*string{}
	}
	ids := map[string]bool{}
	for _, tag := range pool {
		if tag.ID == "" || ids[tag.ID] {
			return nil, nil, errors.New("invalid stored tag identity")
		}
		ids[tag.ID] = true
	}
	return pool, redirects, nil
}

// Keep extension fields and recoverable values from older definitions. Only
// explicitly changed fields of an existing ID are replaced.
func storeTagPool(tx *store.Tx, scope string, previous, pool []tagDefinition) error {
	if slices.Equal(previous, pool) {
		return nil
	}
	var records []map[string]json.RawMessage
	if _, err := tx.Get(tagPoolKey(scope), &records); err != nil {
		return err
	}
	byID := map[string]int{}
	for i, tag := range previous {
		byID[tag.ID] = i
	}
	next := make([]any, 0, len(pool))
	for _, tag := range pool {
		i, exists := byID[tag.ID]
		if !exists {
			next = append(next, tag)
			continue
		}
		record := records[i]
		old := previous[i]
		for _, field := range []struct{ key, old, value string }{{"name", old.Name, tag.Name}, {"emoji", old.Emoji, tag.Emoji}, {"description", old.Description, tag.Description}} {
			if field.old != field.value {
				value, err := json.Marshal(field.value)
				if err != nil {
					return err
				}
				record[field.key] = value
			}
		}
		next = append(next, record)
	}
	return tx.Put(tagPoolKey(scope), next)
}

func tagKey(name string) string { return model.SemanticTagKey(name) }

// Count the same groups a filter can select. Older IDs and memberships stay
// addressable even when they share a key or have no visible filter.
func occupiedTagSlots(pool []tagDefinition) int {
	keys := make(map[string]struct{}, len(pool))
	for _, tag := range pool {
		if key := tagKey(tag.Name); key != "" {
			keys[key] = struct{}{}
		}
	}
	return len(keys)
}

func ambiguousTag(name string) error {
	return fmt.Errorf("multiple stored tag IDs match %q; their memberships are retained", name)
}
func matchTagKey(pool []tagDefinition, name string) (tagDefinition, int) {
	key := tagKey(name)
	var found tagDefinition
	count := 0
	for _, tag := range pool {
		if tagKey(tag.Name) == key {
			found = tag
			count++
		}
	}
	return found, count
}
func findTag(pool []tagDefinition, name string) (tagDefinition, bool) {
	var exact tagDefinition
	matches := 0
	for _, tag := range pool {
		if tag.Name == name {
			exact = tag
			matches++
		}
	}
	if matches > 0 {
		return exact, matches == 1
	}
	tag, count := matchTagKey(pool, name)
	return tag, count == 1
}
func lookupTag(pool []tagDefinition, redirects map[string]*string, name string) (tagDefinition, bool) {
	if resolved := resolveTag(pool, redirects, name); resolved != nil {
		return findTag(pool, *resolved)
	}
	return tagDefinition{}, false
}

// A retained BOM spelling is addressable independently of its current key.
// NEL was collapsed by the old writer, so a name containing it is current.
func legacyBOMKey(name string) (string, bool) {
	if !strings.ContainsRune(name, '\ufeff') || strings.ContainsRune(name, '\u0085') {
		return "", false
	}
	return strings.Join(strings.Fields(cases.Lower(language.Und).String(norm.NFKC.String(name))), " "), true
}

func redirectTagName(redirects map[string]*string, old string, target *string) {
	// Keep incoming names tied to their destination if its spelling is reused.
	for alias, destination := range redirects {
		if destination != nil && *destination == old {
			redirects[alias] = target
		}
	}
	key := tagKey(old)
	if legacy, ok := legacyBOMKey(old); ok {
		redirects[legacy] = target
		// The ordinary spelling may already lead to a different saved ID.
		if _, exists := redirects[key]; exists {
			return
		}
	}
	if key != "" && (target == nil || tagKey(*target) != key) {
		redirects[key] = target
	}
}

// A saved redirect can be one link in an older rename chain. Bypass that
// link for its incoming aliases before the spelling starts naming a new ID.
func reuseTagName(pool []tagDefinition, redirects map[string]*string, name string) {
	key := tagKey(name)
	target, exists := redirects[key]
	if !exists {
		return
	}
	for alias, destination := range redirects {
		if alias == key || destination == nil || tagKey(*destination) != key {
			continue
		}
		if tag, ok := findTag(pool, *destination); ok && tag.Name == *destination {
			continue
		}
		if legacy, ok := legacyBOMKey(*destination); ok {
			if _, exists := redirects[legacy]; exists {
				continue
			}
		}
		redirects[alias] = target
	}
	delete(redirects, key)
}

func resolveTag(pool []tagDefinition, redirects map[string]*string, name string) *string {
	visited := map[string]bool{}
	for !visited[name] {
		visited[name] = true
		if tag, ok := findTag(pool, name); ok && tag.Name == name {
			return &tag.Name
		}
		key := tagKey(name)
		// Old names could retain BOM, but Go's Fields always removed NEL.
		// The old spelling can redirect independently of its current group.
		if oldKey, legacy := legacyBOMKey(name); legacy {
			if target, ok := redirects[oldKey]; ok {
				if target == nil {
					return nil
				}
				name = *target
				continue
			}
		}
		if key == "" {
			return nil
		}
		if target, exists := redirects[key]; exists {
			if target == nil {
				return nil
			}
			name = *target
			continue
		}
		tag, count := matchTagKey(pool, name)
		if count > 1 {
			return nil
		}
		if count == 1 {
			return &tag.Name
		}
		return &name
	}
	return nil
}
func hasTag(pool []tagDefinition, name string) bool {
	_, ok := findTag(pool, name)
	return ok
}
func tagNames(pool []tagDefinition) string {
	names := make([]string, 0, len(pool))
	for _, tag := range pool {
		names = append(names, tag.Name)
	}
	return strings.Join(names, ", ")
}

// Derive membership changes from explicit edits to stable IDs. Pool creation
// and classification of another Thread must not rewrite historical data.
func tagEdits(previous, pool []tagDefinition, redirects map[string]*string) map[string]*tagDefinition {
	current := make(map[string]tagDefinition, len(pool))
	for _, tag := range pool {
		current[tag.ID] = tag
	}
	edits := map[string]*tagDefinition{}
	for _, old := range previous {
		if tag, ok := current[old.ID]; ok {
			if old.Name != tag.Name || old.Emoji != tag.Emoji {
				edits[old.ID] = &tag
			}
		} else {
			edits[old.ID] = nil
			if target, ok := lookupTag(pool, redirects, old.Name); ok {
				edits[old.ID] = &target
			}
		}
	}
	return edits
}
func projectTagEdits(thread tagThread, previous []tagDefinition, redirects map[string]*string, edits map[string]*tagDefinition) ([]string, map[string]string) {
	if len(edits) == 0 {
		return thread.Tags, thread.TagEmojis
	}
	var names []string
	modified := false
	decorations := map[string]string{}
	emojis := maps.Clone(thread.TagEmojis)
	for _, name := range thread.Tags {
		old, found := lookupTag(previous, redirects, name)
		target, changed := edits[old.ID]
		if !found || !changed {
			names = append(names, name)
			continue
		}
		modified = true
		delete(emojis, name)
		if target != nil {
			resultName := target.Name
			if resultName == old.Name {
				resultName = name
			}
			names = append(names, resultName)
			decorations[resultName] = target.Emoji
		}
	}
	if !modified {
		return thread.Tags, thread.TagEmojis
	}
	seen := map[string]bool{}
	result := names[:0]
	for _, name := range names {
		if emoji, changed := decorations[name]; changed {
			if seen[name] {
				continue
			}
			seen[name] = true
			if emojis == nil {
				emojis = map[string]string{}
			}
			emojis[name] = emoji
		}
		result = append(result, name)
	}
	return result, emojis
}
func (c tagsWriteCapability) tagUsage(tx *store.Tx, scope, name string, pool []tagDefinition, redirects map[string]*string) (int, error) {
	threads, err := c.runtime.tagThreads.selectRows(tx.Snapshot(), scope)
	if err != nil {
		return 0, err
	}
	canonical := resolveTag(pool, redirects, name)
	if canonical == nil {
		return 0, nil
	}
	used := 0
	for _, thread := range threads {
		if thread.Archived {
			continue
		}
		for _, tag := range thread.Tags {
			resolved := resolveTag(pool, redirects, tag)
			if resolved != nil && *resolved == *canonical {
				used++
				break
			}
		}
	}
	return used, nil
}
func normalizeTag(value string, limit int, empty bool) (string, error) {
	if strings.ContainsRune(value, 0) {
		return "", errors.New("tag contains NUL")
	}
	if empty {
		value = strings.Join(strings.Fields(value), " ")
	} else {
		value = model.CollapseTagWhitespace(value)
		if taglabel.HasEmojiPrefix(value) {
			return "", errors.New("tag name must not have an emoji prefix; supply emoji separately")
		}
	}
	if (!empty && value == "") || len(utf16.Encode([]rune(value))) > limit {
		return "", errors.New("tag text outside permitted length")
	}
	return value, nil
}

// Assignments store text names; this denormalized projection lets every catalog
// and archived-thread envelope carry decoration without changing identity.
func tagEmojis(pool []tagDefinition, names []string) map[string]string {
	result := map[string]string{}
	for _, name := range names {
		if tag, ok := findTag(pool, name); ok {
			result[name] = tag.Emoji
		}
	}
	return result
}
