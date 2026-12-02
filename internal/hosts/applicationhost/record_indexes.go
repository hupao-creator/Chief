package applicationhost

import (
	"fmt"
	"slices"
	"strings"

	"github.com/hupao-creator/Chief/internal/core/model"
	"github.com/hupao-creator/Chief/internal/core/plugin"
	"github.com/hupao-creator/Chief/internal/core/store"
)

type indexWrite struct {
	hash string
	keys []string
}

type recordIndex struct {
	writes   map[string]indexWrite
	records  store.RecordSnapshot
	byRecord map[string][]string
	byKey    map[string]map[string]struct{}
}

func (h *Host) recordIndex(collection, indexID string) *recordIndex {
	if h.indexes == nil {
		h.indexes = map[string]*recordIndex{}
	}
	id := collection + ":" + indexID
	if h.indexes[id] == nil {
		h.indexes[id] = &recordIndex{byRecord: map[string][]string{}, byKey: map[string]map[string]struct{}{}, writes: map[string]indexWrite{}}
	}
	return h.indexes[id]
}

// An admitted Report is already in hand at write or full-refresh time. Keep
// its source keys with its exact hash so a subsequent tag edit does not have
// to read unrelated document bodies to bring the reverse index up to date.
func (r *recordReader) rememberTagBindings(definition plugin.ThreadTypeDefinition, record model.VersionedRecord) error {
	collection, err := r.collection(definition.CollectionID)
	if err != nil {
		return err
	}
	id := definition.Tags.SourceIndex()
	for _, index := range collection.Indexes {
		if index.ID != id {
			continue
		}
		keys, err := index.Keys(record.Value)
		if err != nil {
			return err
		}
		hash, found := r.tx.RecordHash(recordKey(definition.CollectionID, record.ID))
		if !found {
			return fmt.Errorf("source record not found: %s", record.ID)
		}
		h := r.host
		h.indexMu.Lock()
		defer h.indexMu.Unlock()
		h.recordIndex(definition.CollectionID, id).writes[record.ID] = indexWrite{hash, keys}
		return nil
	}
	return fmt.Errorf("unknown tag source index: %s", id)
}

func (r *recordReader) Count(collection string) (int, error) {
	if _, err := r.collection(collection); err != nil {
		return 0, err
	}
	if err := r.access(recordKey(collection, "")); err != nil {
		return 0, err
	}
	return r.current().Count(recordKey(collection, "")), nil
}

func (r *recordReader) LookupIDs(collection, indexID, key string) ([]string, error) {
	definition, err := r.collection(collection)
	if err != nil {
		return nil, err
	}
	if err = r.access(recordKey(collection, "")); err != nil {
		return nil, err
	}
	var index *plugin.RecordIndex
	for i := range definition.Indexes {
		if definition.Indexes[i].ID == indexID {
			index = &definition.Indexes[i]
			break
		}
	}
	if index == nil {
		return nil, fmt.Errorf("unknown collection index: %s/%s", collection, indexID)
	}
	snapshot := r.current()
	h := r.host
	h.indexMu.Lock()
	defer h.indexMu.Unlock()
	cache := h.recordIndex(collection, indexID)
	// Stage derivations before mutating the cache: a failed projector must not
	// leave a half-applied index paired with its previous snapshot.
	changed := map[string][]string{}
	prefix := recordKey(collection, "")
	records := snapshot.RecordPrefix(prefix)
	for _, recordKey := range records.ChangedKeys(cache.records) {
		id := strings.TrimPrefix(recordKey, prefix)
		hash, found := snapshot.RecordHash(recordKey)
		var keys []string
		if found {
			if write, ok := cache.writes[id]; ok && hash == write.hash {
				keys = write.keys
			} else {
				var record model.VersionedRecord
				if _, err := snapshot.Get(recordKey, &record); err != nil {
					return nil, err
				}
				var err error
				keys, err = index.Keys(record.Value)
				if err != nil {
					return nil, err
				}
			}
			keys = slices.Clone(keys)
			slices.Sort(keys)
			keys = slices.Compact(keys)
		} else {
			delete(cache.writes, id)
		}
		changed[id] = keys
	}
	for id, keys := range changed {
		for _, old := range cache.byRecord[id] {
			delete(cache.byKey[old], id)
			if len(cache.byKey[old]) == 0 {
				delete(cache.byKey, old)
			}
		}
		delete(cache.byRecord, id)
		if len(keys) > 0 {
			cache.byRecord[id] = keys
		}
		for _, value := range keys {
			if cache.byKey[value] == nil {
				cache.byKey[value] = map[string]struct{}{}
			}
			cache.byKey[value][id] = struct{}{}
		}
	}
	cache.records = records
	ids := make([]string, 0, len(cache.byKey[key]))
	for id := range cache.byKey[key] {
		ids = append(ids, id)
	}
	slices.Sort(ids)
	return ids, nil
}
