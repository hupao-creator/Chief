// Package nativehistory bounds local session enumeration for native adapters.
package nativehistory

import (
	"bufio"
	"context"
	"errors"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

type candidate struct {
	path    string
	updated time.Time
}

// JSONL scans the root and its immediate project directories. Symlinks within
// the root, deeper session trees and non-regular files are outside this scope.
func JSONL(ctx context.Context, root string, limit int) ([]string, error) {
	const entryLimit = 8192
	remaining := entryLimit
	var files []candidate
	var visit func(string, bool) error
	visit = func(dir string, projects bool) error {
		f, err := os.Open(dir)
		if err != nil {
			return err
		}
		defer f.Close()
		for remaining > 0 {
			if err := ctx.Err(); err != nil {
				return err
			}
			entries, err := f.ReadDir(min(128, remaining))
			remaining -= len(entries)
			for _, entry := range entries {
				path := filepath.Join(dir, entry.Name())
				if entry.IsDir() && projects && !strings.HasPrefix(entry.Name(), ".") {
					if err := visit(path, false); err != nil && !errors.Is(err, os.ErrNotExist) {
						return err
					}
				}
				if !entry.Type().IsRegular() || filepath.Ext(path) != ".jsonl" {
					continue
				}
				if info, err := entry.Info(); err == nil {
					files = append(files, candidate{path, info.ModTime()})
				}
			}
			if errors.Is(err, io.EOF) {
				return nil
			}
			if err != nil {
				return err
			}
		}
		return nil
	}
	if err := visit(root, true); err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	sort.Slice(files, func(i, j int) bool {
		if files[i].updated.Equal(files[j].updated) {
			return files[i].path < files[j].path
		}
		return files[i].updated.After(files[j].updated)
	})
	paths := make([]string, 0, min(len(files), limit))
	for _, file := range files[:min(len(files), limit)] {
		paths = append(paths, file.path)
	}
	return paths, nil
}

func ReadJSONL(ctx context.Context, path string, visit func([]byte)) error {
	const sizeLimit = 8 << 20
	f, err := os.Open(path)
	if err != nil {
		return err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return err
	}
	if !info.Mode().IsRegular() || info.Size() > sizeLimit {
		return errors.New("native session exceeds the file budget")
	}
	reader := bufio.NewReaderSize(io.NewSectionReader(f, 0, info.Size()), 64<<10)
	for {
		if err := ctx.Err(); err != nil {
			return err
		}
		line, err := reader.ReadBytes('\n')
		if len(line) > 0 {
			visit(line)
		}
		if errors.Is(err, io.EOF) {
			return nil
		}
		if err != nil {
			return err
		}
	}
}
