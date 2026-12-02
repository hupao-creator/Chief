package runtime

import (
	"context"
	"encoding/json"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"testing"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/internal/core/store"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

func TestTagIdentityProperties(test *testing.T) {
	rapidcheck.Check(test, func(t *rapid.T) {
		ctx := context.Background()
		check := func(err error) {
			t.Helper()
			if err != nil {
				t.Fatal(err)
			}
		}
		db, err := store.Open(filepath.Join(test.TempDir(), "state.sqlite"))
		check(err)
		defer db.Close()
		scope := "/project/Review"
		r := &Runtime{config: Config{Store: db}}
		restoredRoot, err := filepath.EvalSymlinks(test.TempDir())
		check(err)
		alias := filepath.Join(restoredRoot, "saved ")
		actual := filepath.Join(restoredRoot, "restored")
		_, err = db.Update(ctx, func(tx *store.Tx) error {
			return tx.Put("thread:link", model.ThreadRecord{SessionRecord: model.SessionRecord{ID: "link", Cwd: alias}})
		})
		check(err)
		snap := db.Snapshot()
		prior, err := r.captureTagStatusbar(snap, alias)
		check(err)
		if len(prior.Threads) != 1 {
			t.Fatal("missing path lost its task", prior)
		}
		check(os.Mkdir(actual, 0700))
		check(os.Symlink(actual, alias))
		original, err := r.captureTagStatusbar(snap, alias)
		check(err)
		restored, err := r.captureTagStatusbar(snap, actual)
		check(err)
		if len(original.Threads) != 0 || len(restored.Threads) != 1 || restored.Threads[0].ID != "link" {
			t.Fatal("restored directory identity", original, restored)
		}
		writer := tagsWriteCapability{runtime: r, scope: scope, source: "fixture"}
		reader := tagsReadCapability{runtime: r, scope: scope}
		status := func() plugin.TagStatusbar {
			result, err := reader.CaptureStatusbar(ctx)
			check(err)
			return result
		}
		invoke := func(id string, m plugin.TagMutation) (plugin.TagMutationResult, error) {
			wire, e := writer.Mutate(ctx, m, plugin.BackgroundWriteOptions{RequestID: id})
			var result plugin.TagMutationResult
			if e == nil {
				e = json.Unmarshal(wire, &result)
			}
			return result, e
		}
		emoji := "📌"
		create := func(id, name string) (plugin.TagMutationResult, error) {
			return invoke(id, plugin.TagMutation{Kind: "create", Name: &name, Emoji: &emoji, ExpectedRevision: status().Revision})
		}
		member := func(id string, names ...string) model.ThreadRecord {
			emojis := map[string]string{}
			for _, name := range names {
				emojis[name] = emoji
			}
			return model.ThreadRecord{SessionRecord: model.SessionRecord{ID: id, Cwd: scope}, Tags: names, TagEmojis: emojis}
		}
		space := rapid.SampledFrom([]string{"\ufeff", "\u2029", "\u00a0", "\t", "\u2002"}).Draw(t, "ECMAScript-whitespace")
		spellings := rapid.SampledFrom([][2]string{
			{"API", "ＡＰＩ"}, {"ΣΟΣ", "σος"}, {"İ", "i\u0307"}, {"Café", "cafe\u0301"}, {"A B", "Ａ\ufeff B"},
		}).Draw(t, "equivalent-spellings")
		pool := []tagDefinition{
			{ID: "alpha", Name: spellings[0], Emoji: emoji}, {ID: "notes", Name: "Notes", Emoji: emoji},
			{ID: "misc", Name: "Misc", Emoji: emoji}, {ID: "case", Name: "Case", Emoji: emoji}, {ID: "more", Name: "More", Emoji: emoji},
		}
		stored := member("historical", "legacy name", "\u200b")
		stored.TagEmojis = map[string]string{"legacy name": "old decoration"}
		_, err = db.Update(ctx, func(tx *store.Tx) error {
			if err := tx.Put(tagPoolKey(scope), pool); err != nil {
				return err
			}
			for _, row := range []model.ThreadRecord{member("one", spellings[0]), member("two", "Notes"), stored} {
				if err := tx.Put("thread:"+row.ID, row); err != nil {
					return err
				}
			}
			return nil
		})
		check(err)
		before := status()
		result, err := create("reuse", space+spellings[1]+space)
		check(err)
		if result.Status != "applied" || result.Statusbar.Revision != before.Revision || len(result.Statusbar.Tags) != 5 || result.Statusbar.OccupiedSlots != 5 {
			t.Fatal(result)
		}
		if _, err = create("sixth", "new"); err == nil {
			t.Fatal("sixth distinct tag accepted")
		}
		// Restore two different version-one IDs that used to occupy separate slots.
		pool[4] = tagDefinition{ID: "old-bom", Name: spellings[0] + "\ufeff", Emoji: "old decoration"}
		emptyKey := rapid.Bool().Draw(t, "empty-legacy-filter-key")
		if emptyKey {
			pool[3] = tagDefinition{ID: "empty", Name: "\ufeff", Emoji: emoji}
		}
		_, err = db.Update(ctx, func(tx *store.Tx) error {
			encoded, err := json.Marshal(pool)
			if err != nil {
				return err
			}
			var historical []map[string]any
			if err = json.Unmarshal(encoded, &historical); err != nil {
				return err
			}
			historical[4]["retainedStyle"] = "original"
			if err := tx.Put(tagPoolKey(scope), historical); err != nil {
				return err
			}
			target, neighbor := "Misc", "Notes"
			if err := tx.Put(tagRedirectKey(scope), map[string]*string{"notes\ufeff": &target, "net ops": &neighbor}); err != nil {
				return err
			}
			if err := tx.Put("thread:redirected", member("redirected", "Notes\ufeff")); err != nil {
				return err
			}
			if emptyKey {
				if err := tx.Put("thread:empty", member("empty", pool[3].Name)); err != nil {
					return err
				}
			}
			return tx.Put("thread:two", member("two", pool[4].Name))
		})
		check(err)
		if _, err = create("ambiguous", spellings[1]); err == nil {
			t.Fatal("silently chose a historical ID")
		}
		addSlot := func(id, name string, slots int) {
			result, err := create(id, name)
			check(err)
			index := slices.IndexFunc(result.Statusbar.Tags, func(tag plugin.TagStatusDefinition) bool { return tag.Name == name })
			if result.Status != "applied" || index < 0 || result.Statusbar.OccupiedSlots != slots || len(result.Statusbar.Tags) != len(pool)+1 {
				t.Fatal(result)
			}
			pool = append(pool, tagDefinition{ID: result.Statusbar.Tags[index].ID, Name: name, Emoji: emoji, Description: name})
		}
		if emptyKey {
			before := status()
			if before.OccupiedSlots != 3 {
				t.Fatal("empty or duplicate legacy filter used a slot")
			}
			ref := model.ThreadRef{TypeID: "agent", ThreadID: "one"}
			_, err := writer.Execute(ctx, plugin.SemanticTagOperation{Kind: "assign", Thread: &ref, Tags: []string{"  "}}, plugin.BackgroundWriteOptions{RequestID: "blank-alias"})
			if err == nil || status().Revision != before.Revision {
				t.Fatal("blank input matched another saved spelling")
			}
			addSlot("fourth", "Case", 4)
		}
		if status().OccupiedSlots != 4 {
			t.Fatal("colliding legacy names used two slots")
		}
		addSlot("fifth", "More", 5)
		initial := status()
		if _, err := create("sixth-after-legacy", "Sixth"); err == nil || status().Revision != initial.Revision {
			t.Fatal("sixth distinct key was admitted or changed the pool")
		}
		if initial.Capacity != 5 || len(initial.UnassignedThreadIDs) != 0 {
			t.Fatal(initial)
		}
		refs := map[string]string{}
		for _, pair := range initial.Assignments {
			refs[pair.ThreadID] = pair.TagID
		}
		if refs["one"] != "alpha" || refs["two"] != "old-bom" || refs["redirected"] != "misc" || (emptyKey && refs["empty"] != "empty") {
			t.Fatal(refs)
		}
		// Two actors classify different members using the same observed revision.
		// The loser reads the returned status and retries against the new revision.
		ops := []plugin.TagMutation{
			{Kind: "assign", Assignments: []plugin.TagStatusAssignment{{ThreadID: "one", TagID: "old-bom"}}, ExpectedRevision: initial.Revision},
			{Kind: "assign", Assignments: []plugin.TagStatusAssignment{{ThreadID: "two", TagID: "alpha"}}, ExpectedRevision: initial.Revision},
		}
		type answer struct {
			i   int
			res plugin.TagMutationResult
			err error
		}
		done := make(chan answer, 2)
		for i, op := range ops {
			go func() { r, e := invoke(fmt.Sprint("assign", i), op); done <- answer{i, r, e} }()
		}
		a, b := <-done, <-done
		check(a.err)
		check(b.err)
		if a.res.Status == "applied" {
			a, b = b, a
		}
		if a.res.Status != "conflict" || b.res.Status != "applied" {
			t.Fatal(a, b)
		}
		retry := ops[a.i]
		retry.ExpectedRevision = a.res.Statusbar.Revision
		result, err = invoke("retry", retry)
		check(err)
		clear(refs)
		for _, pair := range result.Statusbar.Assignments {
			refs[pair.ThreadID] = pair.TagID
		}
		if result.Status != "applied" || refs["one"] != "old-bom" || refs["two"] != "alpha" {
			t.Fatal(result)
		}
		var kept model.ThreadRecord
		_, err = db.Snapshot().Get("thread:historical", &kept)
		check(err)
		if !slices.Equal(kept.Tags, stored.Tags) || !maps.Equal(kept.TagEmojis, stored.TagEmojis) || kept.Revision != stored.Revision {
			t.Fatal(kept)
		}
		newEmoji := "📚"
		result, err = invoke("decorate", plugin.TagMutation{Kind: "update", TagID: "old-bom", Emoji: &newEmoji, ExpectedRevision: status().Revision})
		check(err)
		if result.Status != "applied" {
			t.Fatal(result)
		}
		pool[4].Emoji = newEmoji
		result, err = invoke("decorate-redirect", plugin.TagMutation{Kind: "update", TagID: "misc", Emoji: &newEmoji, ExpectedRevision: result.Statusbar.Revision})
		check(err)
		var redirected model.ThreadRecord
		_, err = db.Snapshot().Get("thread:redirected", &redirected)
		check(err)
		if result.Status != "applied" || !slices.Equal(redirected.Tags, []string{"Notes\ufeff"}) || redirected.TagEmojis["Notes\ufeff"] != newEmoji {
			t.Fatal(redirected)
		}
		pool[2].Emoji = newEmoji
		var rawPool []map[string]any
		_, err = db.Snapshot().Get(tagPoolKey(scope), &rawPool)
		check(err)
		if rawPool[4]["retainedStyle"] != "original" {
			t.Fatal(rawPool[4])
		}
		after, _, err := readTags(db.Snapshot(), scope)
		check(err)
		if !slices.Equal(after, pool) {
			t.Fatal(after)
		}
		// NEL belongs to a new name. Its own rename and the saved redirect
		// for a space-separated name address different IDs.
		rename := func(name string) {
			changed, err := invoke("rename-"+name, plugin.TagMutation{Kind: "update", TagID: "misc", Name: &name, ExpectedRevision: status().Revision})
			check(err)
			if changed.Status != "applied" || changed.Statusbar.OccupiedSlots != 5 {
				t.Fatal(changed)
			}
		}
		lookup := func(query, want string) {
			usage, err := reader.CaptureUsage(ctx, query)
			check(err)
			if usage.CanonicalName == nil || *usage.CanonicalName != want {
				t.Fatalf("lookup %q: %+v, want %q", query, usage, want)
			}
		}
		rename("Net\u0085Ops")
		lookup("net\u0085ops", "Net\u0085Ops")
		rename("Fresh")
		lookup("Net\u0085Ops", "Fresh")
		lookup("Net Ops", "Notes")
		result, err = invoke("assign-before-merge", plugin.TagMutation{Kind: "assign",
			Assignments: []plugin.TagStatusAssignment{{ThreadID: "one", TagID: pool[len(pool)-1].ID}}, ExpectedRevision: status().Revision})
		check(err)
		if result.Status != "applied" {
			t.Fatal(result)
		}
		_, err = writer.Execute(ctx, plugin.SemanticTagOperation{Kind: "merge", Names: []string{"More"}, Target: "Notes\ufeff", Emoji: &emoji}, plugin.BackgroundWriteOptions{RequestID: "merge-to-old-redirect"})
		check(err)
		merged := status()
		if merged.OccupiedSlots != 4 || !slices.Contains(merged.Assignments, plugin.TagStatusAssignment{ThreadID: "one", TagID: "misc"}) {
			t.Fatal(merged)
		}
		if emptyKey {
			visible := "Visible"
			result, err := invoke("rename-empty", plugin.TagMutation{Kind: "update", TagID: "empty", Name: &visible, ExpectedRevision: merged.Revision})
			check(err)
			if result.Status != "applied" || result.Statusbar.OccupiedSlots != 5 {
				t.Fatal(result)
			}
			lookup("\ufeff", visible)
		}
		checkTagNameReentry(t, r, spellings[0])
	})
}

// The old pool renamed its plain spelling first. Its BOM-suffixed sibling
// was still assigned when the upgraded host took over.
func checkTagNameReentry(t *rapid.T, r *Runtime, name string) {
	t.Helper()
	const scope = "/project/SavedRedirects"
	ctx := context.Background()
	reader := tagsReadCapability{runtime: r, scope: scope}
	writer := tagsWriteCapability{runtime: r, scope: scope, source: "fixture"}
	archive, changed, emoji := "Archive", "Revised", "📌"
	retained := name + "\ufeff"
	pool := []tagDefinition{{ID: "older", Name: archive, Emoji: emoji}, {ID: "bom", Name: retained, Emoji: emoji}}
	_, err := r.config.Store.Update(ctx, func(tx *store.Tx) error {
		if err := tx.Put(tagPoolKey(scope), pool); err != nil {
			return err
		}
		intermediate := "Backend"
		if err := tx.Put(tagRedirectKey(scope), map[string]*string{model.SemanticTagKey(name): &archive, "chain\ufeff": &intermediate, "backend": &archive}); err != nil {
			return err
		}
		for _, tag := range pool {
			row := model.ThreadRecord{SessionRecord: model.SessionRecord{ID: tag.ID, Cwd: scope}, Tags: []string{tag.Name}, TagEmojis: map[string]string{tag.Name: emoji}}
			if err := tx.Put("thread:"+row.ID, row); err != nil {
				return err
			}
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	lookup := func(query, wantName string, wantIDs ...string) {
		usage, err := reader.CaptureUsage(ctx, query)
		if err != nil {
			t.Fatal(err)
		}
		var ids []string
		for _, thread := range usage.Threads {
			ids = append(ids, thread.Ref.ThreadID)
		}
		if usage.CanonicalName == nil || *usage.CanonicalName != wantName || !slices.Equal(ids, wantIDs) {
			t.Fatalf("saved spelling %q: %+v, want %q with %v", query, usage, wantName, wantIDs)
		}
	}
	lookup(name, archive, "older")
	lookup(retained, retained, "bom")
	mutate := func(change plugin.TagMutation) plugin.TagStatusbar {
		status, err := reader.CaptureStatusbar(ctx)
		if err != nil {
			t.Fatal(err)
		}
		change.ExpectedRevision = status.Revision
		wire, err := writer.Mutate(ctx, change, plugin.BackgroundWriteOptions{RequestID: change.Kind + "-" + *change.Name})
		if err != nil {
			t.Fatal(err)
		}
		var result plugin.TagMutationResult
		if err := json.Unmarshal(wire, &result); err != nil || result.Status != "applied" {
			t.Fatalf("mutation: %s (%v)", wire, err)
		}
		return result.Statusbar
	}
	mutate(plugin.TagMutation{Kind: "update", TagID: "bom", Name: &changed})
	lookup(name, archive, "older")
	lookup(retained, changed, "bom")
	final := mutate(plugin.TagMutation{Kind: "create", Name: &name, Emoji: &emoji})
	lookup(name, name)
	lookup(retained, changed, "bom")
	lookup(archive, archive, "older")
	if len(final.Tags) != 3 || final.OccupiedSlots != 3 || !slices.Contains(final.Assignments, plugin.TagStatusAssignment{ThreadID: "bom", TagID: "bom"}) {
		t.Fatal(final)
	}
	reused := "Backend"
	lookup("Chain\ufeff", archive, "older")
	mutate(plugin.TagMutation{Kind: "create", Name: &reused, Emoji: &emoji})
	lookup("Backend", reused)
	lookup("Chain\ufeff", archive, "older")
}
