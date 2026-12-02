package workspaces

import (
	"errors"
	"path/filepath"
	"strings"
)

// Git registration and Thread publication cannot share a transaction. Record the
// actual allocation before invoking Git. A receipt alone never grants authority.
type creationIntent struct {
	OwnerThreadID   string            `json:"ownerThreadId"`
	BaseCwd         string            `json:"baseCwd"`
	Root            string            `json:"root"`
	ExecutionCwd    string            `json:"executionCwd"`
	CommonDirectory string            `json:"commonDirectory"`
	RootIdentity    directoryIdentity `json:"rootIdentity"`
	ExpectedHeadOID string            `json:"expectedHeadOid"`
}

func (i creationIntent) validate() error {
	if err := ownerID(i.OwnerThreadID); err != nil {
		return err
	}
	if !filepath.IsAbs(i.BaseCwd) || len(i.BaseCwd) > 16384 || strings.ContainsRune(i.BaseCwd, 0) {
		return errors.New("invalid selected directory in worktree creation receipt")
	}
	for _, path := range []string{i.Root, i.ExecutionCwd, i.CommonDirectory} {
		if !recoveryPath(path) {
			return errors.New("invalid worktree creation receipt path")
		}
	}
	id := i.RootIdentity
	if !within(i.Root, i.ExecutionCwd) || ManagedStagingStem(filepath.Base(filepath.Dir(i.Root))) == "" || !oidPattern.MatchString(i.ExpectedHeadOID) ||
		!identityPattern.MatchString(id.Dev) || !identityPattern.MatchString(id.Ino) || !identityPattern.MatchString(id.Birthtime) {
		return errors.New("invalid worktree creation receipt identity")
	}
	return nil
}

func (m *Manager) recordCreation(intent creationIntent) error {
	if err := intent.validate(); err != nil {
		return err
	}
	m.creations = append(m.creations, intent)
	if err := m.persist(m.proofs); err != nil {
		m.creations = m.creations[:len(m.creations)-1]
		return err
	}
	return nil
}

// Replace the intent and the proof in the same durable registry write.
func (m *Manager) finishCreation(root string, proofs map[string]ownershipProof) error {
	previous := m.creations
	m.creations = nil
	for _, i := range previous {
		if i.Root != root {
			m.creations = append(m.creations, i)
		}
	}
	if err := m.persist(proofs); err != nil {
		m.creations = previous
		return err
	}
	return nil
}

func (m *Manager) retainUnpublished(r registry, records []PersistedOwner) {
	m.creations = r.Creations
	owners := make(map[string]bool, len(records))
	for _, row := range records {
		owners[row.OwnerThreadID] = true
	}
	for _, p := range r.Entries {
		if !owners[p.OwnerThreadID] && p.InitialGrantPending && p.RemovalStage == "" {
			m.unpublished = append(m.unpublished, p)
		}
	}
}
