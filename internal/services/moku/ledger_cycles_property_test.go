package moku

import (
	"context"
	"encoding/json"
	"fmt"
	"path/filepath"
	"testing"
	"time"

	"github.com/hupao-creator/Chief/tools/verification/pbt/rapidcheck"
	"pgregory.net/rapid"
)

func TestLedgerCycleAttributionProperties(t *testing.T) {
	rapidcheck.Check(t, func(rt *rapid.T) {
		ctx := context.Background()
		path := filepath.Join(t.TempDir(), "ledger.json")
		open := func() *TelemetryLedger {
			l, err := OpenTelemetryLedger(path, LedgerOptions{})
			if err != nil {
				rt.Fatal(err)
			}
			return l
		}
		ledger := open()
		reopen := func() {
			if err := ledger.Close(ctx); err != nil {
				rt.Fatal(err)
			}
			ledger = open()
		}
		record := func(sample map[string]any) {
			b, err := json.Marshal(sample)
			if err != nil {
				rt.Fatal(err)
			}
			if err := ledger.Record(ctx, b); err != nil {
				rt.Fatal(err)
			}
		}
		type totals struct{ tokens, dollars int }
		var want []totals
		var late, all []map[string]any
		periods := rapid.IntRange(2, 4).Draw(rt, "periods")
		explicitReset := rapid.Bool().Draw(rt, "provider-reset-time")
		for i := 0; i < periods; i++ {
			start := 1000 * (i + 1)
			percent := 90 - 30*i
			token := map[string]any{"id": "tokens", "metering": "token", "usedPercent": percent, "usageAttribution": map[string]any{"type": "all"}}
			money := map[string]any{"id": "balance", "metering": "monetary", "usedPercent": percent, "usageAttribution": map[string]any{"type": "matching", "keys": []string{"account:A"}}}
			if explicitReset {
				reset := time.UnixMilli(int64(start + 999)).UTC().Format(time.RFC3339Nano)
				token["resetsAt"], money["resetsAt"] = reset, reset
			}
			record(map[string]any{"type": "window-reading", "observedAt": start, "windows": []any{token, money}})
			var expected totals
			for _, account := range []string{"A", "B"} {
				amount := rapid.IntRange(1, 20).Draw(rt, "usage")
				offset := rapid.SampledFrom([]int{0, 1, 998, 999}).Draw(rt, "event-offset")
				sample := map[string]any{"type": "execution-usage", "sampleId": fmt.Sprintf("%d-%s", i, account), "usageKind": "generation",
					"observedAt": start + offset, "model": "m", "outputTokens": amount, "costUsd": amount, "attributionKeys": []string{"account:" + account}}
				expected.tokens += amount
				if account == "A" {
					expected.dollars += amount
				}
				all = append(all, sample)
				if rapid.Bool().Draw(rt, "late") {
					late = append(late, sample)
				} else {
					record(sample)
				}
			}
			want = append(want, expected)
		}
		reopen()
		for i := len(late) - 1; i >= 0; i-- {
			record(late[i])
		}
		reopen()
		for _, sample := range all {
			record(sample)
		}
		view, err := ledger.Read(ctx)
		if err != nil {
			rt.Fatal(err)
		}
		type cycle struct {
			FirstReading struct{ UsedPercent int }
			ByModel      []struct{ OutputTokens, CostUsd, UsageEvents int }
		}
		var result struct {
			Windows []struct {
				ID     string
				Ledger struct {
					CurrentCycle    cycle
					CompletedCycles []cycle
				}
			}
		}
		if err := json.Unmarshal(view, &result); err != nil {
			rt.Fatal(err)
		}
		if len(result.Windows) != 2 || result.Windows[0].ID != "balance" || result.Windows[1].ID != "tokens" {
			rt.Fatalf("missing windows: %s", view)
		}
		for _, window := range result.Windows {
			cycles := append([]cycle{window.Ledger.CurrentCycle}, window.Ledger.CompletedCycles...)
			if len(cycles) != periods {
				rt.Fatalf("%s: got %d periods, want %d: %s", window.ID, len(cycles), periods, view)
			}
			for n, c := range cycles {
				i := periods - 1 - n
				if c.FirstReading.UsedPercent != 90-30*i || len(c.ByModel) != 1 {
					rt.Fatalf("%s: missing usage or native reading in period %d: %s", window.ID, i, view)
				}
				row := c.ByModel[0]
				if window.ID == "tokens" && (row.OutputTokens != want[i].tokens || row.UsageEvents != 2) ||
					window.ID == "balance" && (row.OutputTokens != 0 || row.CostUsd != want[i].dollars || row.UsageEvents != 1) {
					rt.Fatalf("%s: period %d has %+v, expected totals %+v: %s", window.ID, i, row, want[i], view)
				}
			}
		}
		if err := ledger.Close(ctx); err != nil {
			rt.Fatal(err)
		}
	})
}
