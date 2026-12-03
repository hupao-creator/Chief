package runtime_test

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"math"
	"slices"
	"strings"
	"testing"
	"unicode/utf8"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

// PBT-ROLE-HISTORY-BUDGET checks the JSON string actually placed in native
// requests. Raw transcript character counts miss UTF-8 and nested JSON escaping.
func TestRoleHistoryBudgetProperties(test *testing.T) {
	rapidcheck.Check(test, func(t *rapid.T) {
		count := rapid.IntRange(1, 80).Draw(t, "facts")
		token := rapid.SampledFrom([]string{"a", "界", "😀", "<>&", "\\\"", "\n\t", "\u2028"}).Draw(t, "text")
		items := make([]plugin.RoleHistoryItem, 0, count)
		last := map[string]int{}
		for i := range count {
			id := fmt.Sprint(rapid.IntRange(0, 2*count).Draw(t, "id"))
			text := strings.Repeat(token, rapid.SampledFrom([]int{1, 30, 120, 1100, 8192}).Draw(t, "length"))
			items = append(items, plugin.RoleHistoryItem{ID: id, Kind: "user", Text: text})
			last[id] = i
		}
		input := model.AgentInput{Parts: []model.AgentInputPart{{Kind: "text", Text: strings.Repeat(token, rapid.IntRange(0, 4000).Draw(t, "current-length"))}}}
		reserved := 0
		for range rapid.IntRange(0, 6).Draw(t, "attachments") {
			kind := rapid.SampledFrom([]string{"image", "local-file", "audio"}).Draw(t, "kind")
			size := rapid.SampledFrom([]int64{0, 68, 2000, 8000, 30000, 1 << 20, math.MaxInt64}).Draw(t, "source-bytes")
			input.Parts = append(input.Parts, model.AgentInputPart{Kind: kind, File: &model.InputFile{ID: "current-file", Size: size}})
			minimum := 4096
			if kind == "image" {
				minimum = 8192
			}
			reserved += max(minimum, base64.StdEncoding.EncodedLen(int(min(size, 48*1024))))
		}
		current := string(raw(input))
		contexts := []plugin.ContextEntry{{ID: "current-scope", Content: "Current directory"}}
		history := plugin.BoundRoleHandoff("chief", items, input, contexts)
		prepared := history.UserInput(input)
		if history == nil {
			if current != string(raw(prepared)) {
				t.Fatal("omission changed the current input")
			}
			return
		}
		if len(prepared.Parts) != len(input.Parts)+1 || prepared.Parts[0].Text != history.Text() {
			t.Fatal("history entered a separate turn or replaced the request")
		}
		prepared.Parts = prepared.Parts[1:]
		if current != string(raw(prepared)) || current != string(raw(input)) {
			t.Fatal("encoding changed the current input or attachment")
		}
		wire, err := json.Marshal(history.Text())
		if err != nil {
			t.Fatal(err)
		}
		if len(wire) > 16*1024 || len(history.Items) > 32 || len(wire)+len(current)+reserved > 48*1024 {
			t.Fatal("escaped wire input exceeded its budget")
		}
		at := -1
		for _, item := range history.Items {
			i, exists := last[item.ID]
			if !exists || i <= at || !utf8.ValidString(item.Text) || !strings.HasPrefix(items[i].Text, item.Text) || item.Truncated != (item.Text != items[i].Text) {
				t.Fatal("history lost order, duplicated a stable ID, or clipped a scalar without marking it")
			}
			at = i
		}
		if !slices.Equal(wire, raw(plugin.BoundRoleHandoff("chief", items, input, contexts).Text())) {
			t.Fatal("identical inputs changed the final encoding")
		}
	})
}
