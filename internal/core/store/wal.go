package store

import (
	"context"
	"crypto/rand"
	"encoding/binary"
	"encoding/hex"
	"fmt"
	"io"
	"reflect"
	"runtime"
	"runtime/debug"
	"strings"
	"time"

	"github.com/hupao-creator/Chief/internal/platform/diagnostics"
)

// A native writer often receives a context detached from the original command.
// Capture just two producer PCs on that goroutine, before the Store's FIFO hop.
// Symbols are resolved once per active bucket when its summary is emitted.
type walOrigin struct {
	source   string
	caller   [2]uintptr
	callback uintptr
}
type walOriginKey struct{}

// WithWALSource accepts a code-owned source such as a registered application
// command or Harness descriptor. Caller arguments and resource IDs are private.
func WithWALSource(ctx context.Context, source string) context.Context {
	if !diagnostics.WALEnabled() {
		return ctx
	}
	origin := walOrigin{source: walLabel(source)}
	runtime.Callers(3, origin.caller[:])
	return context.WithValue(ctx, walOriginKey{}, origin)
}

// Forward transaction ownership through the shared public/private thread mutators.
func WithWALCallback[T any](ctx context.Context, callback func(*T) error) context.Context {
	if !diagnostics.WALEnabled() || ctx.Value(walOriginKey{}) != nil {
		return ctx
	}
	return context.WithValue(ctx, walOriginKey{}, walOrigin{callback: reflect.ValueOf(callback).Pointer()})
}

func (o walOrigin) labels() (source, site string) {
	if o.callback != 0 {
		f := runtime.FuncForPC(o.callback)
		if f != nil {
			_, line := f.FileLine(o.callback)
			name := walSymbol(f.Name())
			return name, fmt.Sprintf("%s:%d", name, line)
		}
	}
	var sites []string
	if o.caller[0] != 0 {
		frames := runtime.CallersFrames(o.caller[:])
		for {
			f, more := frames.Next()
			if n := walSymbol(f.Function); n != "other" {
				sites = append(sites, fmt.Sprintf("%s:%d", n, f.Line))
			}
			if !more || len(sites) == len(o.caller) {
				break
			}
		}
	}
	if len(sites) == 0 {
		if o.source == "" {
			return "other", "other"
		}
		return o.source, "other"
	}
	return o.source, strings.Join(sites, "-")
}

var walSymbolTrim = strings.NewReplacer("/", ".", "(", "", ")", "", "*", "")

func walSymbol(symbol string) string {
	if n, ok := strings.CutPrefix(symbol, "github.com/hupao-creator/Chief/internal/"); ok {
		return walLabel(walSymbolTrim.Replace(n))
	}
	return "other"
}

// Bound even future plugin or compiler-generated symbols to public ASCII
// fields. This also keeps the entire event below the unified-log record cap.
func walLabel(s string) string {
	if len(s) == 0 || len(s) > 160 {
		return "other"
	}
	for _, c := range s {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' ||
			c == '.' || c == ':' || c == '_' || c == '-') {
			return "other"
		}
	}
	return s
}

type walTotals struct{ commits, failed, unknown, pages int64 }
type walWindow struct {
	id, seq          uint64
	pageBytes, pages int64
	available        bool
	start            time.Time
	byOrigin         map[walOrigin]walTotals
}

const walInterval = time.Minute
const walBurstBytes = 8 << 20

func (d *database) startWALDiagnostics() {
	if !diagnostics.WALEnabled() {
		return
	}
	// An OS PID can be reused with the same executable and profile. Give
	// each open a fresh public identity independent of all database values.
	var nonce [8]byte
	if _, err := io.ReadFull(rand.Reader, nonce[:]); err != nil {
		diagnostics.WAL("store.wal_unavailable reason=identity")
		return
	}
	id := binary.LittleEndian.Uint64(nonce[:]) >> 1
	if id == 0 {
		id = 1
	}
	pageBytes, err := d.integer("PRAGMA page_size")
	_, ok := d.handle.TakeCacheWrites()
	d.wal = &walWindow{id: id, seq: 1, pageBytes: pageBytes, available: err == nil && ok && pageBytes > 0,
		start: time.Now(), byOrigin: make(map[walOrigin]walTotals)}
	status := "unavailable"
	if d.wal.available {
		status = "available"
	}
	revision, dirty := walBuildIdentity()
	diagnostics.WAL(fmt.Sprintf("store.wal_open store=%d page_bytes=%d counter=%s revision=%s dirty=%s", d.wal.id, pageBytes, status, revision, dirty))
}

// Go VCS metadata is optional. Never pass raw build setting values to the log.
func walBuildIdentity() (revision, dirty string) {
	revision, dirty = "unknown", "unknown"
	if build, ok := debug.ReadBuildInfo(); ok {
		for _, setting := range build.Settings {
			switch setting.Key {
			case "vcs.revision":
				if len(setting.Value) == 40 || len(setting.Value) == 64 {
					if digest, err := hex.DecodeString(setting.Value); err == nil {
						revision = hex.EncodeToString(digest)
					}
				}
			case "vcs.modified":
				if setting.Value == "false" || setting.Value == "true" {
					dirty = setting.Value
				}
			}
		}
	}
	return revision, dirty
}

// Only the serialized writer reads this connection's counter. The reset at
// every attempt also handles auto-checkpoints, WAL rewinds and page spills.
func (d *database) recordWAL(origin walOrigin, err error) {
	w := d.wal
	if w == nil {
		return
	}
	now := time.Now()
	if now.Sub(w.start) >= walInterval {
		w.flush(w.start.Add(walInterval), "interval")
		w.start = now
	}
	pages, ok := d.handle.TakeCacheWrites()
	if !ok {
		// A failed reset leaves no trusted baseline for the next writer.
		w.available = false
	}
	c := w.byOrigin[origin]
	if err != nil {
		c.failed++
		c.unknown++
		// SQLite defines no subsequent cache-write count after page I/O
		// fails. Keep marking coverage gaps until this handle reopens.
		if !knownRejection(err) {
			w.available = false
		}
	} else {
		c.commits++
		if w.available {
			c.pages += pages
			w.pages += pages
		} else {
			c.unknown++
		}
	}
	w.byOrigin[origin] = c
	if w.pages*(w.pageBytes+24) >= walBurstBytes && (w.seq == 1 || now.Sub(w.start) >= time.Second) {
		w.flush(now, "burst")
	}
}

func (w *walWindow) flush(now time.Time, reason string) {
	// Report only keys and times derived from completed transactions. A long
	// suspend or blocked transaction can postpone this timer or Close.
	if now.Sub(w.start) > walInterval {
		now = w.start.Add(walInterval)
	}
	// Inlining or an external call site can give distinct PC buckets the
	// same printable labels. Emit each public identity exactly once.
	type label struct{ source, site string }
	rows := make(map[label]walTotals, len(w.byOrigin))
	for origin, c := range w.byOrigin {
		source, site := origin.labels()
		k := label{source, site}
		t := rows[k]
		t.commits += c.commits
		t.failed += c.failed
		t.unknown += c.unknown
		t.pages += c.pages
		rows[k] = t
	}
	for k, c := range rows {
		diagnostics.WAL(fmt.Sprintf("store.wal store=%d window=%d start_ms=%d end_ms=%d reason=%s sources=%d source=%s site=%s commits=%d failed=%d pages=%d page_bytes=%d unknown=%d",
			w.id, w.seq, w.start.UnixMilli(), now.UnixMilli(), reason, len(rows), k.source, k.site, c.commits, c.failed, c.pages, w.pageBytes, c.unknown))
	}
	if len(w.byOrigin) != 0 {
		w.seq++
	}
	clear(w.byOrigin)
	w.start = now
	w.pages = 0
}

func (w *walWindow) closed(err error) {
	status := "completed"
	if err != nil {
		status = "failed"
	}
	diagnostics.WAL(fmt.Sprintf("store.wal_close store=%d last_window=%d status=%s", w.id, w.seq-1, status))
}
