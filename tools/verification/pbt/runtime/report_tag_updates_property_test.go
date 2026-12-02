package runtime_test

import (
	"context"
	"encoding/json"
	"maps"
	"path/filepath"
	"slices"
	"testing"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/internal/core/store"
	"github.com/hupao-creator/Chief/internal/hosts/applicationhost"
	"github.com/hupao-creator/Chief/internal/plugins/applications/report"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

func TestReportTagUpdateProperties(test *testing.T) {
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
		a := model.ThreadRef{TypeID: "agent", ThreadID: "a"}
		b := model.ThreadRef{TypeID: "agent", ThreadID: "b"}
		c := model.ThreadRef{TypeID: "agent", ThreadID: "c"}
		old := rapid.SampledFrom([]string{"ＡＰＩ\ufeff", "Legacy", "网络"}).Draw(t, "old-name")
		oldSource := report.TagSource{SemanticTags: []string{old}, DirectoryTags: []string{"original"}, TagEmojis: map[string]string{old: "📌"}}
		prefix := "application:" + report.CollectionID + ":"
		_, err = db.Update(ctx, func(tx *store.Tx) error {
			if err := tx.Put("settings", model.DefaultSettings(nil)); err != nil {
				return err
			}
			for id, refs := range map[string][]model.ThreadRef{"joined": {a, b}, "old-owner": {a}, "unrelated": {c}} {
				d := report.Data{Title: id, Scope: "/project", ShortDescription: "memo", HTML: "<p>original</p>", Emoji: "📌", ContentRevision: "revision", TagSources: map[string]report.TagSource{}}
				for _, ref := range refs {
					d.RelatedExecutions = append(d.RelatedExecutions, model.ExecutionRef{Thread: ref, ExecutionID: "run"})
					d.TagSources[ref.ThreadID] = oldSource
				}
				raw, e := json.Marshal(d)
				if e != nil {
					return e
				}
				if e = tx.Put(prefix+id, model.VersionedRecord{ID: id, Revision: 7, CreatedAt: 1, UpdatedAt: 1, Value: raw}); e != nil {
					return e
				}
			}
			return nil
		})
		check(err)
		host, err := applicationhost.New(ctx, applicationhost.Config{Store: db, Applications: []plugin.Application{report.New()}})
		check(err)
		initial := db.Snapshot()
		neighbor, _ := initial.RecordHash(prefix + "unrelated")
		apply := func(effect plugin.SemanticTagEffect) {
			_, e := db.Update(ctx, func(tx *store.Tx) error { return host.ApplySemanticTags(tx, effect) })
			check(e)
		}
		inspect := func(id string, revision int64, want map[string]report.TagSource) {
			t.Helper()
			var row model.VersionedRecord
			found, e := db.Snapshot().Get(prefix+id, &row)
			check(e)
			if !found || row.Revision != revision {
				t.Fatalf("%s revision %d, want %d", id, row.Revision, revision)
			}
			d, e := report.ParseData(row.Value)
			check(e)
			for ref, s := range want {
				actual := d.TagSources[ref]
				if !slices.Equal(actual.SemanticTags, s.SemanticTags) || !slices.Equal(actual.DirectoryTags, s.DirectoryTags) || !maps.Equal(actual.TagEmojis, s.TagEmojis) {
					t.Fatalf("%s/%s: %+v, want %+v", id, ref, actual, s)
				}
			}
		}
		change := func(ref model.ThreadRef, name string) plugin.ThreadTagSnapshot {
			return plugin.ThreadTagSnapshot{Thread: ref, Tags: model.TagProjection{SemanticTags: []string{name}, DirectoryTags: []string{"project"}, TagEmojis: map[string]string{name: "📐"}}}
		}
		first, second := change(a, "API"), change(b, "Docs")
		source := func(s plugin.ThreadTagSnapshot) report.TagSource {
			return report.TagSource{SemanticTags: s.Tags.SemanticTags, DirectoryTags: s.Tags.DirectoryTags, TagEmojis: s.Tags.TagEmojis}
		}
		apply(plugin.SemanticTagEffect{Partial: true, SourceThreads: []plugin.ThreadTagSnapshot{first, second}})
		inspect("joined", 8, map[string]report.TagSource{"a": source(first), "b": source(second)})
		inspect("old-owner", 8, map[string]report.TagSource{"a": source(first)})
		apply(plugin.SemanticTagEffect{Partial: true, SourceThreads: []plugin.ThreadTagSnapshot{first}})
		inspect("joined", 8, map[string]report.TagSource{"b": source(second)})
		cleared := second
		cleared.Tags.SemanticTags = []string{}
		cleared.Tags.TagEmojis = map[string]string{}
		apply(plugin.SemanticTagEffect{Partial: true, SourceThreads: []plugin.ThreadTagSnapshot{cleared}, Removed: []model.ThreadRef{a}})
		removed := source(first)
		removed.DirectoryTags = []string{}
		inspect("joined", 9, map[string]report.TagSource{"a": removed, "b": source(cleared)})
		inspect("old-owner", 9, map[string]report.TagSource{"a": removed})
		unchanged, _ := db.Snapshot().RecordHash(prefix + "unrelated")
		if unchanged != neighbor {
			t.Fatal("unrelated Report changed")
		}
		apply(plugin.SemanticTagEffect{SourceThreads: []plugin.ThreadTagSnapshot{first}})
		missing := oldSource
		missing.DirectoryTags = []string{}
		inspect("unrelated", 8, map[string]report.TagSource{"c": missing})
		inspect("old-owner", 10, map[string]report.TagSource{"a": source(first)})
	})
}
