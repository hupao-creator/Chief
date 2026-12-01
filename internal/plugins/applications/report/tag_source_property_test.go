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
		firstEmoji := "📌"
		if rapid.Bool().Draw(t, "absent-decoration-map") {
			source.TagEmojis = nil
			firstEmoji = "🏷️"
		}
		ref := model.ExecutionRef{Thread: model.ThreadRef{TypeID: "agent", ThreadID: "task"}, ExecutionID: "run"}
		designRef := model.ExecutionRef{Thread: model.ThreadRef{TypeID: "agent", ThreadID: "design"}, ExecutionID: "run"}
		design := TagSource{SemanticTags: []string{"Design"}, DirectoryTags: []string{}, TagEmojis: map[string]string{"Design": "📐"}}
		value := Data{Title: "Report", ShortDescription: "An old report", HTML: "<p>Content</p>", Emoji: "📌", Scope: "/project", ContentRevision: "revision", RelatedExecutions: []model.ExecutionRef{ref, designRef}, TagSources: map[string]TagSource{"task": source, "design": design}}
		wire, err := json.Marshal(value)
		if err != nil {
			t.Fatal(err)
		}
		read, err := ParseData(wire)
		if err != nil {
			t.Fatal(err)
		}
		projection := ProjectTags(read)
		wantEmojis := map[string]string{first: firstEmoji, "\u200b📌X": "🏷️", "Legacy": "🏷️", "Design": "📐"}
		if !slices.Equal(projection.SemanticTags, []string{first, "\u200b📌X", "Legacy", "Design"}) || !maps.Equal(projection.TagEmojis, wantEmojis) {
			t.Fatal(projection)
		}
		change, err := (threadExtensions{}).Apply(model.ApplicationThreadRecord{VersionedRecord: model.VersionedRecord{Value: wire}}, plugin.SemanticTagEffect{})
		if err != nil {
			t.Fatal(err)
		}
		read, err = ParseData(change.Value)
		if err != nil {
			t.Fatal(err)
		}
		kept := read.TagSources["task"]
		if !slices.Equal(kept.SemanticTags, source.SemanticTags) || !maps.Equal(kept.TagEmojis, source.TagEmojis) || len(kept.DirectoryTags) != 0 {
			t.Fatal(kept)
		}
	})
}
