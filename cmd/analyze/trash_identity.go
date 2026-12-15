//go:build darwin

package main

import (
	"fmt"
	"os"
	"path/filepath"
	"syscall"
)

// A confirmation binds the directory entry, not just its path. Lstat keeps
// symlink identity separate from its destination; the normal Trash protection
// policy still checks both the written path and its resolved destination.
type trashIdentity struct {
	entry          os.FileInfo
	parent         os.FileInfo
	resolvedParent string
}

func inspectTrashIdentity(path string) (trashIdentity, error) {
	if err := validateTrashTarget(path); err != nil {
		return trashIdentity{}, err
	}
	entry, err := os.Lstat(path)
	if err != nil {
		return trashIdentity{}, err
	}
	resolvedParent, err := filepath.EvalSymlinks(filepath.Dir(path))
	if err != nil {
		return trashIdentity{}, err
	}
	parent, err := os.Stat(resolvedParent)
	if err != nil {
		return trashIdentity{}, err
	}
	return trashIdentity{entry: entry, parent: parent, resolvedParent: resolvedParent}, nil
}

func sameTrashObject(before, now os.FileInfo) bool {
	if before == nil || now == nil || !os.SameFile(before, now) || before.Mode().Type() != now.Mode().Type() {
		return false
	}
	// Birth time protects against inode reuse without rejecting normal edits
	// or a multi-selection that removes a child before its parent.
	a, aOK := before.Sys().(*syscall.Stat_t)
	b, bOK := now.Sys().(*syscall.Stat_t)
	return aOK && bOK && a.Birthtimespec == b.Birthtimespec
}

func (expected trashIdentity) verify(path string) error {
	actual, err := inspectTrashIdentity(path)
	if err != nil {
		return err
	}
	if expected.resolvedParent != actual.resolvedParent || !sameTrashObject(expected.parent, actual.parent) || !sameTrashObject(expected.entry, actual.entry) {
		return fmt.Errorf("target changed since confirmation: %s", path)
	}
	return nil
}

func (m model) visibleTrashPaths() []string {
	var paths []string
	if m.showLargeFiles && len(m.largeMultiSelected) > 0 {
		for _, file := range m.largeFiles {
			if m.largeMultiSelected[file.Path] {
				paths = append(paths, file.Path)
			}
		}
	} else if !m.showLargeFiles && len(m.multiSelected) > 0 {
		for _, entry := range m.entries {
			if m.multiSelected[entry.Path] && entry.State != scanUnavailable {
				paths = append(paths, entry.Path)
			}
		}
	} else if m.deleteTarget != nil {
		target := m.deleteTarget.Path
		if m.showLargeFiles {
			for _, file := range m.largeFiles {
				if file.Path == target {
					return []string{target}
				}
			}
		} else {
			for _, entry := range m.entries {
				if entry.Path == target && entry.State != scanUnavailable {
					return []string{target}
				}
			}
		}
	}
	return paths
}

func (m *model) clearTrashConfirmation() {
	m.deleteConfirm = false
	m.deleteTarget = nil
	m.deleteIdentities = nil
}

func (m *model) captureTrashConfirmation() {
	paths := m.visibleTrashPaths()
	if len(paths) == 0 {
		m.clearTrashConfirmation()
		return
	}
	identities := make(map[string]trashIdentity, len(paths))
	for _, path := range paths {
		identity, err := inspectTrashIdentity(path)
		if err != nil {
			m.clearTrashConfirmation()
			m.status = "Nothing to move to Trash"
			return
		}
		identities[path] = identity
	}
	m.deleteIdentities = identities
}

func verifyTrashConfirmation(paths []string, identities map[string]trashIdentity) bool {
	if len(paths) == 0 || len(paths) != len(identities) {
		return false
	}
	for _, path := range paths {
		identity, ok := identities[path]
		if !ok || identity.verify(path) != nil {
			return false
		}
	}
	return true
}
