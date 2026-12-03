package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"runtime"
	"time"

	"github.com/hupao-creator/Chief/internal/core/model"
	core "github.com/hupao-creator/Chief/internal/core/runtime"
	"github.com/hupao-creator/Chief/internal/core/store"
	"github.com/hupao-creator/Chief/internal/services/moku"
)

func checkMokuList(ctx context.Context, rt *core.Runtime, db *store.Store, ids []string) {
	readPage := func(request json.RawMessage) (json.RawMessage, error) {
		records, err := rt.OrdinaryThreadSummaries(ctx)
		if err != nil {
			return nil, err
		}
		return moku.ListThreads(records, request)
	}
	type row struct {
		ThreadID, Title, Status string
		UpdatedAt               int64
	}
	sample := func(stage string, request json.RawMessage, total int, want row) string {
		runtime.GC()
		var before, after runtime.MemStats
		runtime.ReadMemStats(&before)
		start := time.Now()
		wire, err := readPage(request)
		elapsed := time.Since(start)
		runtime.ReadMemStats(&after)
		must(err)
		var page struct {
			OK           bool
			Count, Total int
			NextCursor   string
			Threads      []row
		}
		must(json.Unmarshal(wire, &page))
		if !page.OK || page.Total != total || page.Count != 1 || len(page.Threads) != 1 || page.Threads[0] != want || (page.NextCursor != "") != (total > 1) {
			panic(fmt.Sprintf("%s: unexpected page %s", stage, wire))
		}
		must(json.NewEncoder(os.Stdout).Encode(map[string]any{
			"stage": stage, "result": wire, "ns": elapsed.Nanoseconds(),
			"allocatedBytes": after.TotalAlloc - before.TotalAlloc, "allocations": after.Mallocs - before.Mallocs,
		}))
		return page.NextCursor
	}
	const epoch = 1700000000000
	request := json.RawMessage(`{"limit":1}`)
	first := row{ids[0], "Fixture", "completed", epoch}
	cursor := sample("list-first", request, len(ids), first)
	for range 3 {
		sample("list-repeat", request, len(ids), first)
	}
	next, err := json.Marshal(map[string]any{"limit": 1, "cursor": cursor})
	must(err)
	sample("list-next", next, len(ids), row{ids[1], "Fixture", "completed", epoch})

	// Query immediately after each commit. The catalog publisher may still
	// refer to the prior snapshot, and the new ID has no order entry.
	var inserted model.ThreadRecord
	ok, err := db.Snapshot().Get("thread:"+ids[0], &inserted)
	must(err)
	if !ok {
		panic("missing fixture thread")
	}
	inserted.ID, inserted.Title, inserted.UpdatedAt = "unlisted", "Added", epoch+1
	key := "thread:" + inserted.ID
	put := func(value any) {
		_, err := db.Update(ctx, func(tx *store.Tx) error { return tx.Put(key, value) })
		must(err)
	}
	put(inserted)
	sample("list-insert", request, len(ids)+1, row{inserted.ID, "Added", "completed", epoch + 1})
	inserted.Title = "Renamed"
	inserted.Tags = []string{"API"}
	inserted.Observation.BackgroundWork = &model.PublicBackgroundWork{Status: "running"}
	put(inserted)
	sample("list-rename", request, len(ids)+1, row{inserted.ID, "Renamed", "waiting-for-background", epoch + 1})
	sample("list-filter", json.RawMessage(`{"limit":1,"statuses":["waiting-for-background"],"tags":["api"]}`),
		1, row{inserted.ID, "Renamed", "waiting-for-background", epoch + 1})
	archived := true
	inserted.Archived = &archived
	put(inserted)
	sample("list-archive", request, len(ids), first)
	put("malformed Thread record")
	if _, err := readPage(request); err == nil {
		panic("listing accepted an invalid replacement")
	}
	_, err = db.Update(ctx, func(tx *store.Tx) error { return tx.Delete(key) })
	must(err)
	sample("list-delete", request, len(ids), first)
}
