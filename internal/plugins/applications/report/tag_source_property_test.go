package report

import (
	"encoding/json"
	"maps"
	"slices"
	"testing"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

func TestHistoricalReportTagProperties(test *testing.T) {
	rapidcheck.Check(test, func(t *rapid.T) {
		space := rapid.SampledFrom([]string{"\ufeff", "\t", "\u00a0"}).Draw(t, "whitespace")
		first, other := "API", "ＡＰＩ"+space
		source := TagSource{SemanticTags: []string{first, other, "\u200b📌X", "Legacy"}, DirectoryTags: []string{"project"}, TagEmojis: map[string]string{first: "📌", "Legacy": "old decoration", "Design": "🧨"}}
		absentFirst := rapid.Bool().Draw(t, "absent-decoration-map")
		ref := model.ExecutionRef{Thread: model.ThreadRef{TypeID: "agent", ThreadID: "task"}, ExecutionID: "run"}
		designRef := model.ExecutionRef{Thread: model.ThreadRef{TypeID: "agent", ThreadID: "design"}, ExecutionID: "run"}
		design := TagSource{SemanticTags: []string{"Design"}, DirectoryTags: []string{}, TagEmojis: map[string]string{"Design": "📐"}}
		value := Data{Title: "Report", ShortDescription: "An old report", HTML: "<p>Content</p>", Emoji: "📌", Scope: "/project", ContentRevision: "revision", RelatedExecutions: []model.ExecutionRef{ref, designRef}, TagSources: map[string]TagSource{"task": source, "design": design}}
		wire, err := json.Marshal(value)
		if err != nil {
			t.Fatal(err)
		}
		object, err := model.DecodeObject(wire)
		if err != nil {
			t.Fatal(err)
		}
		fields := object["tagSources"].(map[string]any)["task"].(map[string]any)
		contract := dataContract()
		wireValue := func() json.RawMessage {
			raw, err := json.Marshal(object)
			if err != nil {
				t.Fatal(err)
			}
			return raw
		}
		invalid := []any{nil, "wrong type", []string{}, map[string]any{first: 1}, map[string]any{first: nil}}
		for _, bad := range invalid {
			fields["tagEmojis"] = bad
			if _, err := contract.Parse(wireValue()); err == nil {
				t.Fatalf("accepted tagEmojis=%#v", bad)
			}
		}
		// Encode omission and an empty object explicitly. Both can project
		// the same icon while still having different durable shapes.
		cases := []map[string]string{source.TagEmojis, nil, {}}
		if absentFirst {
			cases[0], cases[1] = cases[1], cases[0]
		}
		for _, decoration := range cases {
			if decoration == nil {
				delete(fields, "tagEmojis")
			} else {
				fields["tagEmojis"] = decoration
			}
			admitted, err := contract.Parse(wireValue())
			if err != nil {
				t.Fatal(err)
			}
			read, err := ParseData(admitted)
			if err != nil {
				t.Fatal(err)
			}
			projection := ProjectTags(read)
			wantEmojis := map[string]string{first: "🏷️", "\u200b📌X": "🏷️", "Legacy": "🏷️", "Design": "📐"}
			if len(decoration) != 0 {
				wantEmojis[first] = "📌"
			}
			if !slices.Equal(projection.SemanticTags, []string{first, "\u200b📌X", "Legacy", "Design"}) || !maps.Equal(projection.TagEmojis, wantEmojis) {
				t.Fatal(projection)
			}
			change, err := (threadExtensions{}).Apply(model.ApplicationThreadRecord{VersionedRecord: model.VersionedRecord{Value: admitted}}, plugin.SemanticTagEffect{})
			if err != nil {
				t.Fatal(err)
			}
			read, err = ParseData(change.Value)
			if err != nil {
				t.Fatal(err)
			}
			kept := read.TagSources["task"]
			if !slices.Equal(kept.SemanticTags, source.SemanticTags) || (kept.TagEmojis == nil) != (decoration == nil) ||
				!maps.Equal(kept.TagEmojis, decoration) || len(kept.DirectoryTags) != 0 {
				t.Fatalf("historical source changed: %+v (expected decoration %#v)", kept, decoration)
			}
		}
	})
}
