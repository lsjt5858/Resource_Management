//go:build darwin

package main

import (
	"context"
	"errors"
	"io/fs"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"

	tea "github.com/charmbracelet/bubbletea"
)

func seedRefreshFixture(t *testing.T, dir string) (string, int64) {
	t.Helper()
	writeFileWithSize(t, filepath.Join(dir, "stale.bin"), 2048)
	writeFileWithSize(t, filepath.Join(dir, "sibling.bin"), 1024)

	var files, dirs, bytes int64
	current := &atomic.Value{}
	current.Store("")
	good, err := scanPathConcurrent(context.Background(), dir, &files, &dirs, &bytes, current)
	if err != nil {
		t.Fatal(err)
	}
	if good.State != scanComplete {
		t.Fatalf("seed scan state = %s", good.State)
	}
	if err := saveCacheToDiskWithOptions(newScanPublication(context.Background(), nil), dir, good, false); err != nil {
		t.Fatal(err)
	}
	if err := storeOverviewSize(dir, good.TotalSize); err != nil {
		t.Fatal(err)
	}
	cachePath, err := getCachePath(dir)
	if err != nil {
		t.Fatal(err)
	}
	return cachePath, good.TotalSize
}

// F094: an R-initiated cache-bypassing refresh that fails with a transient
// error (deadline exceeded, canceled) must keep the persisted good directory
// cache entry and overview snapshot. The memory display still drops stale rows
// and reports an unavailable/transient state; only the on-disk artifacts
// survive unchanged.
func TestRefreshTransientFailureKeepsPersistedCacheAndSnapshot(t *testing.T) {
	home := scanHome(t)
	t.Setenv("HOME", home)
	resetOverviewSnapshotForTest()
	t.Cleanup(resetOverviewSnapshotForTest)

	dir := filepath.Join(home, "target")
	cachePath, goodSize := seedRefreshFixture(t, dir)
	beforeDigest := fileDigest(t, cachePath)

	for _, tc := range []struct {
		name string
		err  error
	}{
		{"deadline exceeded", context.DeadlineExceeded},
		{"canceled", context.Canceled},
	} {
		t.Run(tc.name, func(t *testing.T) {
			m := newPopulatedDirModel(dir)
			updated, cmd := m.updateKey(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune("r")})
			m = updated.(model)

			startMsg := extractLiveScanStartMsg(t, cmd)
			updated, _ = m.Update(startMsg)
			m = updated.(model)

			updated, _ = m.Update(scanResultMsg{id: m.liveScanID, path: dir, err: tc.err})
			m = updated.(model)

			afterDigest := fileDigest(t, cachePath)
			if afterDigest != beforeDigest {
				t.Fatalf("transient refresh replaced disk cache: digest %s -> %s", beforeDigest, afterDigest)
			}
			stored, state, err := loadStoredOverviewMeasurement(dir)
			if err != nil || stored != goodSize || state != scanComplete {
				t.Fatalf("transient refresh dropped overview snapshot: size=%d state=%s err=%v", stored, state, err)
			}

			if len(m.entries) != 0 || len(m.entriesAll) != 0 {
				t.Fatalf("expected stale memory rows cleared, got entries=%+v", m.entries)
			}
			if m.scanState != scanUnavailable || !m.scanTransient {
				t.Fatalf("expected unavailable transient state, got state=%s transient=%v", m.scanState, m.scanTransient)
			}
			if view := m.View(); strings.Contains(view, "stale.bin") {
				t.Fatalf("stale row stayed visible after transient refresh failure:\n%s", view)
			}
		})
	}
}

// F094: hard refresh failures still invalidate the persisted directory cache
// entry and overview snapshot, matching the pre-fix cleanup for stale data.
// Permission denials and vanished paths (ErrNotExist) are both hard: vanished
// data cannot be retried into a valid measurement, even though the generic
// transient helper classifies ENOENT as retryable.
func TestRefreshHardFailureStillDropsPersistedCache(t *testing.T) {
	home := scanHome(t)
	t.Setenv("HOME", home)
	resetOverviewSnapshotForTest()
	t.Cleanup(resetOverviewSnapshotForTest)

	dir := filepath.Join(home, "target")

	for _, tc := range []struct {
		name string
		err  error
	}{
		{"permission denied", fs.ErrPermission},
		{"vanished path", fs.ErrNotExist},
	} {
		t.Run(tc.name, func(t *testing.T) {
			seedRefreshFixture(t, dir)
			m := newPopulatedDirModel(dir)
			updated, cmd := m.updateKey(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune("r")})
			m = updated.(model)

			startMsg := extractLiveScanStartMsg(t, cmd)
			updated, _ = m.Update(startMsg)
			m = updated.(model)

			updated, _ = m.Update(liveScanStartMsg{id: m.liveScanID, path: dir, err: tc.err})
			m = updated.(model)

			if _, err := loadCacheFromDisk(dir); err == nil {
				t.Fatal("expected persisted directory cache removed after hard refresh failure")
			}
			if _, _, err := loadStoredOverviewMeasurement(dir); err == nil {
				t.Fatal("expected overview snapshot removed after hard refresh failure")
			}
			if len(m.entries) != 0 || len(m.entriesAll) != 0 {
				t.Fatalf("expected stale memory rows cleared, got entries=%+v", m.entries)
			}
			if m.scanState != scanUnavailable {
				t.Fatalf("expected scanUnavailable, got %s", m.scanState)
			}
			if view := m.View(); strings.Contains(view, "stale.bin") {
				t.Fatalf("stale row stayed visible after hard refresh failure:\n%s", view)
			}
		})
	}
}

func overviewEntryByPath(m model, path string) (dirEntry, bool) {
	for _, e := range m.entries {
		if e.Path == path {
			return e, true
		}
	}
	return dirEntry{}, false
}

// F094: an overview R refresh must not repaint the persisted snapshot into the
// rows or the in-memory size cache before the new measurement arrives. The
// snapshot stays on disk untouched until a hard failure drops it.
func TestRefreshOverviewDoesNotPaintPersistedSnapshotBeforeMeasure(t *testing.T) {
	home := scanHome(t)
	t.Setenv("HOME", home)
	resetOverviewSnapshotForTest()
	t.Cleanup(resetOverviewSnapshotForTest)

	const goodSize = 48 * 1024
	if err := storeOverviewSize(home, goodSize); err != nil {
		t.Fatal(err)
	}

	m := newModel(home, true)
	m.path = "/" // overview mode requires the overview root path
	if warm, ok := overviewEntryByPath(m, home); !ok || warm.Size != goodSize {
		t.Fatalf("precondition: warm overview row = %+v", warm)
	}

	updated, _ := m.updateKey(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune("r")})
	m = updated.(model)

	pending, ok := overviewEntryByPath(m, home)
	if !ok {
		t.Fatal("home overview row missing after refresh")
	}
	if pending.Size >= 0 {
		t.Fatalf("R refresh painted old snapshot size %d before measure", pending.Size)
	}
	if _, ok := m.overviewSizeCache[home]; ok {
		t.Fatal("R refresh kept the old persisted size in overviewSizeCache")
	}

	stored, state, err := loadStoredOverviewMeasurement(home)
	if err != nil || stored != goodSize || state != scanComplete {
		t.Fatalf("snapshot disturbed before measure: size=%d state=%s err=%v", stored, state, err)
	}
}

// F094: a transient overview refresh failure keeps the persisted snapshot; a
// hard failure (permission denial) drops it.
func TestRefreshOverviewFailureClassification(t *testing.T) {
	home := scanHome(t)
	t.Setenv("HOME", home)
	resetOverviewSnapshotForTest()
	t.Cleanup(resetOverviewSnapshotForTest)

	const goodSize = 48 * 1024
	if err := storeOverviewSize(home, goodSize); err != nil {
		t.Fatal(err)
	}

	t.Run("transient keeps snapshot", func(t *testing.T) {
		m := newModel(home, true)
		m.path = "/"
		updated, _ := m.updateKey(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune("r")})
		m = updated.(model)

		pub := m.overviewScanningSet[home]
		updated, _ = m.Update(overviewSizeMsg{publication: pub, Path: home, Err: context.DeadlineExceeded})
		m = updated.(model)

		stored, state, err := loadStoredOverviewMeasurement(home)
		if err != nil || stored != goodSize || state != scanComplete {
			t.Fatalf("transient overview refresh dropped snapshot: size=%d state=%s err=%v", stored, state, err)
		}
		if !m.refreshBypass {
			t.Fatal("refresh flag cleared while other overview rows are still in flight")
		}
	})

	t.Run("hard failure drops snapshot", func(t *testing.T) {
		for _, tc := range []struct {
			name string
			err  error
		}{
			{"permission denied", fs.ErrPermission},
			{"vanished path", fs.ErrNotExist},
		} {
			t.Run(tc.name, func(t *testing.T) {
				if err := storeOverviewSize(home, goodSize); err != nil {
					t.Fatal(err)
				}
				m := newModel(home, true)
				m.path = "/"
				updated, _ := m.updateKey(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune("r")})
				m = updated.(model)

				pub := m.overviewScanningSet[home]
				updated, _ = m.Update(overviewSizeMsg{publication: pub, Path: home, Err: tc.err})
				m = updated.(model)

				if _, _, err := loadStoredOverviewMeasurement(home); err == nil {
					t.Fatal("expected overview snapshot removed after hard refresh failure")
				}
			})
		}
	})
}

// F094: the overview probe's initial Stat error must stay wrapped so vanished
// paths are recognized as ErrNotExist and classified as a hard refresh failure
// (not retried as transient, not misread as permission).
func TestOverviewStatErrorPreservesErrNotExistClass(t *testing.T) {
	home := scanHome(t)
	t.Setenv("HOME", home)
	missing := filepath.Join(home, "gone-dir")

	_, err := measureOverviewSizeWithPublication(context.Background(), missing, newScanPublication(context.Background(), nil))
	if !errors.Is(err, fs.ErrNotExist) {
		t.Fatalf("stat err = %v, want wrapped fs.ErrNotExist", err)
	}
	if isPermissionFailure(err) {
		t.Fatal("vanished path misclassified as permission failure")
	}
	if refreshFailureKeepsPersistedCache(err) {
		t.Fatal("vanished path must invalidate persisted cache on refresh failure")
	}
}
