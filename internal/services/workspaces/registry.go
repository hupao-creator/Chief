package workspaces

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"syscall"

	"github.com/hupao-creator/Chief/internal/core/model"
)

const maxRegistryBytes = 4 * 1024 * 1024
const maxRegistryEntries = 10000

type registry struct {
	Version   int              `json:"version"`
	Entries   []ownershipProof `json:"entries"`
	Creations []creationIntent `json:"creations,omitempty"`
}

func cloneProofs(in map[string]ownershipProof) map[string]ownershipProof {
	out := make(map[string]ownershipProof, len(in))
	for k, v := range in {
		out[k] = v
	}
	return out
}
func (m *Manager) persist(proofs map[string]ownershipProof) error {
	if len(proofs)+len(m.unpublished)+len(m.creations) > maxRegistryEntries {
		return errors.New("worktree registry exceeds entry limit")
	}
	if m.paths.RegistryPath == "" {
		return nil
	}
	entries := make([]ownershipProof, 0, len(proofs)+len(m.unpublished))
	entries = append(entries, m.unpublished...)
	for _, p := range proofs {
		entries = append(entries, p)
	}
	sort.Slice(entries, func(i, j int) bool {
		if entries[i].Snapshot.Root == entries[j].Snapshot.Root {
			return entries[i].OwnerThreadID < entries[j].OwnerThreadID
		}
		return entries[i].Snapshot.Root < entries[j].Snapshot.Root
	})
	r := registry{Version: 1, Entries: entries, Creations: m.creations}
	if len(r.Creations) != 0 {
		r.Version = 2
	}
	body, err := json.Marshal(r)
	if err != nil {
		return err
	}
	if len(body) > maxRegistryBytes {
		return errors.New("worktree registry exceeds byte limit")
	}
	return atomicPrivate(m.paths.RegistryPath, body)
}
func (m *Manager) load() (registry, error) {
	empty := registry{Version: 1, Entries: []ownershipProof{}}
	if m.paths.RegistryPath == "" {
		return empty, nil
	}
	body, err := readRegular(m.paths.RegistryPath, maxRegistryBytes)
	if errors.Is(err, os.ErrNotExist) {
		return empty, nil
	}
	if err != nil {
		return empty, err
	}
	info, err := os.Lstat(m.paths.RegistryPath)
	if err != nil {
		return empty, err
	}
	st, ok := info.Sys().(*syscall.Stat_t)
	if !ok || st.Uid != uint32(os.Getuid()) || info.Mode().Perm()&0077 != 0 {
		return empty, errors.New("ownership registry is not private")
	}
	var result registry
	dec := json.NewDecoder(bytes.NewReader(body))
	dec.DisallowUnknownFields()
	if err = dec.Decode(&result); err != nil {
		return empty, err
	}
	if dec.Decode(&struct{}{}) != io.EOF {
		return empty, errors.New("ownership registry has trailing JSON")
	}
	if (result.Version != 1 && result.Version != 2) || (result.Version == 2) != (len(result.Creations) != 0) || result.Entries == nil || len(result.Entries)+len(result.Creations) > maxRegistryEntries {
		return empty, errors.New("invalid current worktree registry format/entry count")
	}
	for _, intent := range result.Creations {
		if err := intent.validate(); err != nil {
			return empty, err
		}
	}
	// Require all authority fields, including the false-valued initial-grant flag.
	var raw struct {
		Entries []map[string]json.RawMessage `json:"entries"`
	}
	if err = json.Unmarshal(body, &raw); err != nil {
		return empty, err
	}
	for i, p := range result.Entries {
		delete(raw.Entries[i], "removalStage")
		delete(raw.Entries[i], "createdDirectories")
		if len(raw.Entries[i]) != 5 {
			return empty, fmt.Errorf("proof %d has missing authority fields", i)
		}
		if err = validateProof(p); err != nil {
			return empty, fmt.Errorf("proof %d: %w", i, err)
		}
	}
	return result, nil
}

var identityPattern = regexp.MustCompile(`^[0-9]+(?:\.[0-9]+)?$`)
var oidPattern = regexp.MustCompile(`(?i)^[0-9a-f]{40,64}$`)

func validateProof(p ownershipProof) error {
	if p.RemovalStage != "" && p.RemovalStage != removing && p.RemovalStage != unregistered {
		return errors.New("unknown worktree removal stage")
	}
	if err := ownerID(p.OwnerThreadID); err != nil {
		return err
	}
	s := p.Snapshot
	for _, path := range []string{s.Root, s.ExecutionCwd, s.BaseRoot, s.StagingRoot, s.CommonDirectory, s.GitDirectory, s.ObjectDirectory, s.PackedRefsLock} {
		if len(path) > 16384 || !filepath.IsAbs(path) || filepath.Clean(path) != path || strings.ContainsRune(path, 0) {
			return errors.New("invalid canonical proof path")
		}
	}
	ids := []directoryIdentity{s.Identity, s.ExecutionCwdIdentity, s.BaseRootIdentity, s.StagingRootIdentity, s.CommonDirectoryIdentity, s.GitDirectoryIdentity, s.ObjectDirectoryIdentity}
	for name, id := range p.CreatedDirectories {
		if !filepath.IsLocal(name) || filepath.Clean(name) != name || name == "." || !within(filepath.Join(s.Root, name), s.ExecutionCwd) {
			return errors.New("created directory outside recorded execution path")
		}
		ids = append(ids, id)
	}
	for _, id := range ids {
		for _, part := range []string{id.Dev, id.Ino, id.Birthtime} {
			if len(part) > 128 || !identityPattern.MatchString(part) {
				return errors.New("invalid directory identity")
			}
		}
	}
	if !oidPattern.MatchString(p.CreationHeadOID) || !oidPattern.MatchString(p.CurrentHeadOID) || !oidPattern.MatchString(s.HeadOID) {
		return errors.New("invalid proof commit OID")
	}
	if s.RepositoryIdentity == "" || len(s.RepositoryIdentity) > 32768 || strings.ContainsRune(s.RepositoryIdentity, 0) {
		return errors.New("invalid repository identity")
	}
	if !within(s.Root, s.ExecutionCwd) || filepath.Dir(s.Root) != s.StagingRoot || s.PackedRefsLock != filepath.Join(s.CommonDirectory, "packed-refs.lock") {
		return errors.New("proof path relationship invalid")
	}
	return nil
}

// Startup loads only the persisted Thread/proof intersection. Git identity and
// restart HEAD recovery are deferred until inspectOwned first uses each root.
// A candidate is never a grant: every observation/admission/write still inspects
// the actual workspace before returning authority.
func (m *Manager) RehydratePersistedOwners(ctx context.Context, threads []model.ThreadRecord) []RecoveryFailure {
	records := make([]PersistedOwner, 0, len(threads))
	for _, t := range threads {
		if t.Worktree != nil {
			records = append(records, PersistedOwner{OwnerThreadID: t.ID, BaseCwd: t.Cwd, Worktree: *t.Worktree})
		}
	}
	return m.loadRecoveryCandidates(ctx, records)
}
