package claude

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"unicode/utf16"

	"golang.org/x/text/unicode/norm"
)

// A negative balance marks a model whose previous result lacked a cost.
type modelCosts map[string]float64

// Absent models start at zero only if the complete starting balance is known.
type costTracker struct {
	previous   modelCosts
	knownStart bool
	resuming   bool
}

func initialCosts(o TransportOptions) costTracker {
	if !o.Resume && o.ForkFromSessionID == "" {
		return costTracker{previous: modelCosts{}, knownStart: true}
	}
	tracker := costTracker{previous: modelCosts{}, resuming: true}
	if o.ForkFromSessionID != "" || o.SessionID == "" || filepath.Base(o.SessionID) != o.SessionID {
		return tracker
	}
	cwd, err := filepath.EvalSymlinks(o.Cwd)
	if err != nil || !filepath.IsAbs(cwd) {
		return tracker
	}
	// Claude sanitizes UTF-16 code units. Its longer project directory names
	// have a runtime-specific hash suffix.
	units := utf16.Encode([]rune(norm.NFC.String(cwd)))
	if len(units) > 200 {
		return tracker
	}
	var project strings.Builder
	for _, c := range units {
		if c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' {
			project.WriteByte(byte(c))
		} else {
			project.WriteByte('-')
		}
	}
	base := nonempty(o.Environment["CLAUDE_CONFIG_DIR"], filepath.Join(o.Environment["HOME"], ".claude"))
	if !filepath.IsAbs(base) {
		base = filepath.Join(o.Cwd, base)
	}
	file, err := os.OpenFile(filepath.Join(base, "projects", project.String(), o.SessionID+".jsonl"), os.O_RDONLY|syscall.O_NONBLOCK, 0)
	if err != nil {
		return tracker
	}
	defer file.Close()
	if baseline := lastCostState(file, o.SessionID); baseline != nil {
		tracker.previous, tracker.knownStart = baseline, true
	}
	return tracker
}

func (t *costTracker) nativeVersion(version string) {
	// Before 2.1.277 a resumed process starts its own counters at zero.
	if !t.resuming {
		return
	}
	var major, minor, patch int
	if n, _ := fmt.Sscanf(version, "%d.%d.%d", &major, &minor, &patch); n == 3 &&
		(major == 1 || major == 2 && (minor == 0 || minor == 1 && patch < 277)) {
		t.previous, t.knownStart = modelCosts{}, true
	}
}

func lastCostState(file *os.File, sessionID string) modelCosts {
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() {
		return nil
	}
	// Bound startup I/O even for large transcripts. Rows before this suffix
	// and a row cut at its start cannot establish a trustworthy baseline.
	const maxTail = 2 << 20
	start := max(int64(0), info.Size()-maxTail)
	tail, err := io.ReadAll(io.NewSectionReader(file, start, info.Size()-start))
	if err != nil {
		return nil
	}
	if start > 0 {
		_, tail, _ = bytes.Cut(tail, []byte{'\n'})
	}
	for len(tail) > 0 {
		last := bytes.LastIndexByte(tail, '\n') + 1
		row := tail[last:]
		tail = tail[:max(0, last-1)]
		var frame struct {
			Type, SessionID string
			ModelUsage      map[string]struct{ CostUSD *float64 }
		}
		if json.Unmarshal(row, &frame) == nil && frame.Type == "cost-state" && frame.SessionID == sessionID {
			if frame.ModelUsage == nil {
				return nil
			}
			costs := modelCosts{}
			for model, entry := range frame.ModelUsage {
				costs[model] = -1
				if entry.CostUSD != nil {
					costs[model] = *entry.CostUSD
				}
			}
			return costs
		}
	}
	return nil
}

// Compare each model independently. A missing model may be absent from a
// partial native report. A decrease is ambiguous; establish a new baseline
// for that model without assigning its lifetime spend to this input.
func (t *costTracker) observe(frame map[string]any) (map[string]float64, bool) {
	t.resuming = false
	rows := obj(frame["modelUsage"])
	deltas := map[string]float64{}
	complete := len(rows) != 0
	if len(rows) == 0 {
		t.previous, t.knownStart = modelCosts{}, false
	}
	for model := range t.previous {
		if _, reported := rows[model]; !reported {
			t.previous[model] = -1
			complete = false
		}
	}
	for model, value := range rows {
		before, observed := t.previous[model]
		cost, ok := obj(value)["costUSD"].(float64)
		if !ok || cost < 0 {
			t.previous[model] = -1
			complete = false
			continue
		}
		t.previous[model] = cost
		if !observed && !t.knownStart || observed && (before < 0 || cost < before) {
			complete = false
			continue
		}
		deltas[model] = cost - before
	}
	// Native per-result usage is authoritative even when restoring a session
	// from a directory hidden by a launcher or when its counters reset.
	if native := obj(frame["model_usage_since_last_result"]); native != nil {
		reported := map[string]float64{}
		for model, row := range native {
			cost, ok := obj(row)["costUSD"].(float64)
			if !ok || cost < 0 {
				return deltas, complete
			}
			reported[model] = cost
		}
		return reported, true
	}
	return deltas, complete
}
