package moku

import (
	"encoding/json"
	"slices"
	"testing"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

func TestListSemanticTagProperties(test *testing.T) {
	rapidcheck.Check(test, func(t *rapid.T) {
		space := rapid.SampledFrom([]string{"\ufeff", "\u2029", "\u00a0", "\t", "\u2002"}).Draw(t, "filter-whitespace")
		names := rapid.SampledFrom([][2]string{
			{"API", "ＡＰＩ"}, {"ΣΟΣ", "σος"}, {"İ", "i\u0307"}, {"Café", "cafe\u0301"}, {"A B", "Ａ\ufeff B"},
		}).Draw(t, "equivalent-spellings")
		member := func(id, name string) model.OrdinaryThreadSummary {
			return model.OrdinaryThreadSummary{ID: id, Cwd: "/project/Review", Status: "idle", Tags: []string{name}}
		}
		records := []model.OrdinaryThreadSummary{member("one", names[0]), member("two", names[0]+"\ufeff"), member("neighbor", names[0]+"\u0085")}
		records[0].Tags = append(records[0].Tags, names[1])
		for _, spelling := range []string{names[0], names[0] + "\ufeff", space + names[1] + space} {
			query, err := json.Marshal(map[string][]string{"tags": {spelling}})
			if err != nil {
				t.Fatal(err)
			}
			wire, err := ListThreads(records, query)
			if err != nil {
				t.Fatal(err)
			}
			var filtered struct {
				Count, Total int
				Threads      []struct{ ThreadID string }
			}
			if err := json.Unmarshal(wire, &filtered); err != nil {
				t.Fatal(err)
			}
			ids := []string{}
			for _, row := range filtered.Threads {
				ids = append(ids, row.ThreadID)
			}
			if filtered.Count != 2 || filtered.Total != 2 || !slices.Equal(ids, []string{"one", "two"}) {
				t.Fatalf("list_threads(%q): %s", spelling, wire)
			}
		}
	})
}
