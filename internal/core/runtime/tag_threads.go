package runtime

import (
	"maps"
	"slices"
	"strings"
	"sync"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/store"
	"github.com/hupao-creator/Chief/internal/services/directorytag"
)

// Only classification fields belong in the index. A legacy or raw record can
// populate it directly without decoding its session, executions or transcript.
type tagThread struct {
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

type tagThreadWrite struct {
	hash string
	row  tagThread
}
type tagThreadIndex struct {
	mu          sync.Mutex
	records     store.RecordSnapshot
	cwdByID     map[string]string
	directories map[string]map[string]tagThread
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
	idx.writes[id] = tagThreadWrite{hash, row}
}

// Empty scope selects all ordinary sources for explicit reconciliation. Reads
// of an individual pool select matching directories from the same staged snapshot.
func (idx *tagThreadIndex) selectRows(s store.Snapshot, scope string) ([]tagThread, error) {
	idx.mu.Lock()
	defer idx.mu.Unlock()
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
					return nil, err
				}
			}
			if !row.Moku && !row.MokuHistory {
				incoming[id] = row
			}
		}
		if idx.directories == nil {
			idx.directories = map[string]map[string]tagThread{}
			idx.cwdByID = map[string]string{}
		}
		for _, key := range changes {
			id := strings.TrimPrefix(key, "thread:")
			if previous, ok := idx.cwdByID[id]; ok {
				delete(idx.directories[previous], id)
				if len(idx.directories[previous]) == 0 {
					delete(idx.directories, previous)
				}
				delete(idx.cwdByID, id)
			}
			if row, ok := incoming[id]; ok {
				next := row.Cwd
				if idx.directories[next] == nil {
					idx.directories[next] = map[string]tagThread{}
				}
				idx.directories[next][id] = row
				idx.cwdByID[id] = next
			}
		}
	}
	idx.records = view
	var rows []tagThread
	// Group by stored cwd. Scope owns filesystem identity and can change when
	// a missing symlink or a managed checkout reappears without a Thread write.
	for cwd, bucket := range idx.directories {
		if scope == "" || directorytag.Scope(cwd) == scope {
			for _, row := range bucket {
				rows = append(rows, row)
			}
		}
	}
	slices.SortFunc(rows, func(a, b tagThread) int { return strings.Compare(a.ID, b.ID) })
	return rows, nil
}

func (idx *tagThreadIndex) clear() {
	idx.mu.Lock()
	defer idx.mu.Unlock()
	idx.records = store.RecordSnapshot{}
	idx.cwdByID = nil
	idx.directories = nil
	idx.writes = nil
}
