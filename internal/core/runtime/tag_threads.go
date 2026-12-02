package runtime

import (
	"context"
	"maps"
	"slices"
	"strings"
	"sync"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/internal/core/store"
	"github.com/hupao-creator/Chief/internal/services/directorytag"
)

// Only classification fields belong in the index. A legacy or raw record can
// populate it directly without decoding its session, executions or transcript.
type tagThread struct {
	Worktree    *model.Worktree   `json:"worktree"`
	ID          string            `json:"id"`
	Cwd         string            `json:"cwd"`
	Title       string            `json:"title"`
	Tags        []string          `json:"tags"`
	TagEmojis   map[string]string `json:"tagEmojis"`
	Archived    bool              `json:"archived"`
	Moku        bool              `json:"moku"`
	MokuHistory bool              `json:"mokuHistory"`
}

func (t tagThread) ref() model.ThreadRef { return model.ThreadRef{ThreadID: t.ID, TypeID: "agent"} }
func (t tagThread) projection() model.TagProjection {
	return threadTags(model.ThreadRecord{SessionRecord: model.SessionRecord{Cwd: t.Cwd}, Tags: t.Tags, TagEmojis: t.TagEmojis})
}

func (t tagThread) executionCwd() string {
	if t.Worktree != nil {
		return t.Worktree.Cwd
	}
	return t.Cwd
}

type taskDirectory struct {
	rows       map[string]tagThread
	executions map[string]int
}

type tagThreadWrite struct {
	hash string
	row  tagThread
}
type tagThreadIndex struct {
	mu          sync.Mutex
	records     store.RecordSnapshot
	cwdByID     map[string]string
	directories map[string]*taskDirectory
	writes      map[string]tagThreadWrite
}

// Hints from the normal writer are usable only for the exact stored bytes.
// A concurrent reader, an aborted transaction or a raw write can never install
// a hint from a different snapshot as classification evidence.
func (idx *tagThreadIndex) remember(tx *store.Tx, record *model.ThreadRecord, id string) {
	idx.mu.Lock()
	defer idx.mu.Unlock()
	if record == nil {
		delete(idx.writes, id)
		return
	}
	if idx.writes == nil {
		idx.writes = map[string]tagThreadWrite{}
	}
	hash, ok := tx.RecordHash("thread:" + id)
	if !ok {
		return
	}
	prior := idx.writes[id].row
	names, icons := prior.Tags, prior.TagEmojis
	if (names == nil) != (record.Tags == nil) || !slices.Equal(names, record.Tags) {
		names = slices.Clone(record.Tags)
	}
	if (icons == nil) != (record.TagEmojis == nil) || !maps.Equal(icons, record.TagEmojis) {
		icons = maps.Clone(record.TagEmojis)
	}
	row := tagThread{ID: id, Cwd: record.Cwd, Title: record.Title, Archived: archived(record), Moku: record.Moku, MokuHistory: record.MokuHistory, Tags: names, TagEmojis: icons}
	if record.Worktree != nil {
		if prior.Worktree != nil && *prior.Worktree == *record.Worktree {
			row.Worktree = prior.Worktree
		} else {
			w := *record.Worktree
			row.Worktree = &w
		}
	}
	idx.writes[id] = tagThreadWrite{hash, row}
}

// reconcile installs classification changes from exactly this snapshot. The caller
// holds mu while updating the rows and their execution-directory counts.
func (idx *tagThreadIndex) reconcile(s store.Snapshot) error {
	view := s.RecordPrefix("thread:")
	changes := view.ChangedKeys(idx.records)
	if len(changes) > 0 {
		incoming := make(map[string]tagThread, len(changes))
		for _, key := range changes {
			id := strings.TrimPrefix(key, "thread:")
			hash, exists := s.RecordHash(key)
			if !exists {
				delete(idx.writes, id)
				continue
			}
			write := idx.writes[id]
			var row tagThread
			if write.hash == hash {
				row = write.row
			} else {
				if _, err := s.Get(key, &row); err != nil {
					return err
				}
			}
			if !row.Moku && !row.MokuHistory {
				incoming[id] = row
			}
		}
		if idx.directories == nil {
			idx.directories = map[string]*taskDirectory{}
			idx.cwdByID = map[string]string{}
		}
		for _, key := range changes {
			id := strings.TrimPrefix(key, "thread:")
			if previous, ok := idx.cwdByID[id]; ok {
				bucket := idx.directories[previous]
				previousExecution := bucket.rows[id].executionCwd()
				bucket.executions[previousExecution]--
				if bucket.executions[previousExecution] == 0 {
					delete(bucket.executions, previousExecution)
				}
				delete(bucket.rows, id)
				if len(bucket.rows) == 0 {
					delete(idx.directories, previous)
				}
				delete(idx.cwdByID, id)
			}
			if row, ok := incoming[id]; ok {
				next := row.Cwd
				if idx.directories[next] == nil {
					idx.directories[next] = &taskDirectory{rows: map[string]tagThread{}, executions: map[string]int{}}
				}
				idx.directories[next].rows[id] = row
				idx.directories[next].executions[row.executionCwd()]++
				idx.cwdByID[id] = next
			}
		}
	}
	idx.records = view
	return nil
}

func (idx *tagThreadIndex) selectRows(s store.Snapshot, scope string) ([]tagThread, error) {
	idx.mu.Lock()
	defer idx.mu.Unlock()
	if err := idx.reconcile(s); err != nil {
		return nil, err
	}
	var rows []tagThread
	// Group by stored cwd. Scope owns filesystem identity and can change when
	// a missing symlink or a managed checkout reappears without a Thread write.
	for cwd, bucket := range idx.directories {
		if scope == "" || directorytag.Scope(cwd) == scope {
			for _, row := range bucket.rows {
				rows = append(rows, row)
			}
		}
	}
	slices.SortFunc(rows, func(a, b tagThread) int { return strings.Compare(a.ID, b.ID) })
	return rows, nil
}

// CaptureExecutionDirectories includes archived ordinary tasks. It returns
// sorted, unique execution paths. The monitor probes them on every cycle.
func (c taskReadCapability) CaptureExecutionDirectories(ctx context.Context) ([]string, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	idx := &c.runtime.tagThreads
	idx.mu.Lock()
	defer idx.mu.Unlock()
	if err := idx.reconcile(c.runtime.config.Store.Snapshot()); err != nil {
		return nil, err
	}
	paths := map[string]struct{}{}
	global := c.binding.Kind == plugin.GlobalScope && c.binding.Scope == ""
	for cwd, bucket := range idx.directories {
		if !global && !c.binding.Allows(directorytag.Scope(cwd)) {
			continue
		}
		for execution := range bucket.executions {
			if execution != "" {
				paths[execution] = struct{}{}
			}
		}
	}
	return slices.Sorted(maps.Keys(paths)), ctx.Err()
}

func (idx *tagThreadIndex) clear() {
	idx.mu.Lock()
	defer idx.mu.Unlock()
	idx.records = store.RecordSnapshot{}
	idx.cwdByID = nil
	idx.directories = nil
	idx.writes = nil
}
