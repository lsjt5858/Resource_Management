//go:build darwin

package main

import (
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"

	tea "github.com/charmbracelet/bubbletea"
)

// recordingActionRunner is the F096 test sink: it records compliant Open /
// Reveal / Preview calls without launching `open`, Finder, or Quick Look.
type recordedOpen struct {
	path   string
	reveal bool
}

type recordingActionRunner struct {
	mu       sync.Mutex
	opens    []recordedOpen
	previews []string
}

func (r *recordingActionRunner) Open(path string, reveal bool) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.opens = append(r.opens, recordedOpen{path: path, reveal: reveal})
	return nil
}

func (r *recordingActionRunner) Preview(path string) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.previews = append(r.previews, path)
	return nil
}

func (r *recordingActionRunner) snapshot() ([]recordedOpen, []string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	opens := append([]recordedOpen(nil), r.opens...)
	previews := append([]string(nil), r.previews...)
	return opens, previews
}

func waitForActionCalls(t *testing.T, runner *recordingActionRunner, wantOpens, wantPreviews int) {
	t.Helper()
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		opens, previews := runner.snapshot()
		if len(opens) >= wantOpens && len(previews) >= wantPreviews {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	opens, previews := runner.snapshot()
	t.Fatalf("timed out waiting for action calls: opens=%d want>=%d, previews=%d want>=%d",
		len(opens), wantOpens, len(previews), wantPreviews)
}

func actionEntryFixture(runner *recordingActionRunner, count int) model {
	entries := make([]dirEntry, 0, count)
	for i := 0; i < count; i++ {
		entries = append(entries, dirEntry{
			Name:  fmt.Sprintf("file_%d.txt", i),
			Path:  fmt.Sprintf("/tmp/p/file_%d.txt", i),
			Size:  int64(10 * (i + 1)),
			IsDir: false,
			State: scanComplete,
		})
	}
	// Keep a directory row last to verify Preview skips folders.
	entries = append(entries, dirEntry{
		Name: "folder", Path: "/tmp/p/folder", Size: 30, IsDir: true, State: scanComplete,
	})
	var filesScanned, dirsScanned, bytesScanned int64
	return model{
		path:          "/tmp/p",
		entriesAll:    entries,
		entries:       entries,
		multiSelected: map[string]bool{},
		filesScanned:  &filesScanned,
		dirsScanned:   &dirsScanned,
		bytesScanned:  &bytesScanned,
		width:         120,
		height:        40,
		actions:       runner,
	}
}

func actionLargeFixture(runner *recordingActionRunner) model {
	files := []fileEntry{
		{Name: "alpha.mp4", Path: "/tmp/p/alpha.mp4", Size: 300},
		{Name: "photo.jpg", Path: "/tmp/p/photo.jpg", Size: 200},
	}
	return model{
		path:               "/tmp/p",
		showLargeFiles:     true,
		largeFilesAll:      files,
		largeFiles:         files,
		largeMultiSelected: map[string]bool{},
		width:              120,
		height:             40,
		actions:            runner,
	}
}

func runeKey(r rune) tea.KeyMsg {
	return tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune{r}}
}

func TestF096OpenSingleEntryRecordsRunnerCall(t *testing.T) {
	runner := &recordingActionRunner{}
	m := actionEntryFixture(runner, 2)

	updated, _ := m.updateKey(runeKey('o'))
	m = updated.(model)

	waitForActionCalls(t, runner, 1, 0)
	opens, _ := runner.snapshot()
	if len(opens) != 1 || opens[0].path != "/tmp/p/file_0.txt" || opens[0].reveal {
		t.Fatalf("unexpected open calls: %+v", opens)
	}
	if m.status != "Opening file_0.txt..." {
		t.Fatalf("status = %q", m.status)
	}
}

func TestF096OpenMultiSelectedEntriesRecordsEachOpen(t *testing.T) {
	runner := &recordingActionRunner{}
	m := actionEntryFixture(runner, 2)

	updated, _ := m.updateKey(tea.KeyMsg{Type: tea.KeySpace})
	m = updated.(model)
	updated, _ = m.updateKey(tea.KeyMsg{Type: tea.KeyDown})
	m = updated.(model)
	updated, _ = m.updateKey(tea.KeyMsg{Type: tea.KeySpace})
	m = updated.(model)
	if len(m.multiSelected) != 2 {
		t.Fatalf("expected 2 selected, got %v", m.multiSelected)
	}

	updated, _ = m.updateKey(runeKey('o'))
	m = updated.(model)

	waitForActionCalls(t, runner, 2, 0)
	opens, _ := runner.snapshot()
	if len(opens) != 2 {
		t.Fatalf("expected 2 open calls, got %+v", opens)
	}
	for _, call := range opens {
		if call.reveal {
			t.Fatalf("open call must not reveal: %+v", call)
		}
	}
}

func TestF096RevealSingleLargeRecordsRevealFlag(t *testing.T) {
	runner := &recordingActionRunner{}
	m := actionLargeFixture(runner)

	updated, _ := m.updateKey(runeKey('f'))
	m = updated.(model)

	waitForActionCalls(t, runner, 1, 0)
	opens, _ := runner.snapshot()
	if len(opens) != 1 || opens[0].path != "/tmp/p/alpha.mp4" || !opens[0].reveal {
		t.Fatalf("unexpected reveal calls: %+v", opens)
	}
}

func TestF096RevealMultiSelectedLargeRecordsEachReveal(t *testing.T) {
	runner := &recordingActionRunner{}
	m := actionLargeFixture(runner)

	updated, _ := m.updateKey(tea.KeyMsg{Type: tea.KeySpace})
	m = updated.(model)
	updated, _ = m.updateKey(tea.KeyMsg{Type: tea.KeyDown})
	m = updated.(model)
	updated, _ = m.updateKey(tea.KeyMsg{Type: tea.KeySpace})
	m = updated.(model)
	if len(m.largeMultiSelected) != 2 {
		t.Fatalf("expected 2 large selected, got %v", m.largeMultiSelected)
	}

	updated, _ = m.updateKey(runeKey('f'))
	m = updated.(model)

	waitForActionCalls(t, runner, 2, 0)
	opens, _ := runner.snapshot()
	if len(opens) != 2 {
		t.Fatalf("expected 2 reveal calls, got %+v", opens)
	}
	for _, call := range opens {
		if !call.reveal {
			t.Fatalf("reveal call must carry reveal=true: %+v", call)
		}
	}
}

func TestF096PreviewOnlyPreviewsFilesNotDirectories(t *testing.T) {
	runner := &recordingActionRunner{}
	m := actionEntryFixture(runner, 1)

	updated, _ := m.updateKey(runeKey('p'))
	m = updated.(model)
	waitForActionCalls(t, runner, 0, 1)

	// Move onto the trailing directory row; Preview must stay a no-op there,
	// preserving the original single-file-only P semantics.
	updated, _ = m.updateKey(tea.KeyMsg{Type: tea.KeyDown})
	m = updated.(model)
	updated, _ = m.updateKey(runeKey('p'))
	m = updated.(model)

	_, previews := runner.snapshot()
	if len(previews) != 1 || previews[0] != "/tmp/p/file_0.txt" {
		t.Fatalf("unexpected preview calls: %v", previews)
	}
}

func TestF096PreviewLargeFileRecordsCall(t *testing.T) {
	runner := &recordingActionRunner{}
	m := actionLargeFixture(runner)

	updated, _ := m.updateKey(runeKey('p'))
	m = updated.(model)

	waitForActionCalls(t, runner, 0, 1)
	_, previews := runner.snapshot()
	if len(previews) != 1 || previews[0] != "/tmp/p/alpha.mp4" {
		t.Fatalf("unexpected preview calls: %v", previews)
	}
}

func TestF096BatchOpenAndRevealCapAtTwenty(t *testing.T) {
	t.Run("open cap", func(t *testing.T) {
		runner := &recordingActionRunner{}
		m := actionEntryFixture(runner, 21)
		for i := 0; i < 21; i++ {
			m.multiSelected[fmt.Sprintf("/tmp/p/file_%d.txt", i)] = true
		}

		updated, _ := m.updateKey(runeKey('o'))
		m = updated.(model)

		opens, _ := runner.snapshot()
		if len(opens) != 0 {
			t.Fatalf("cap must not dispatch open calls, got %+v", opens)
		}
		if m.status != "Too many items to open, max 20, selected 21" {
			t.Fatalf("status = %q", m.status)
		}
	})

	t.Run("reveal cap", func(t *testing.T) {
		runner := &recordingActionRunner{}
		m := actionEntryFixture(runner, 21)
		for i := 0; i < 21; i++ {
			m.multiSelected[fmt.Sprintf("/tmp/p/file_%d.txt", i)] = true
		}

		updated, _ := m.updateKey(runeKey('f'))
		m = updated.(model)

		opens, _ := runner.snapshot()
		if len(opens) != 0 {
			t.Fatalf("cap must not dispatch reveal calls, got %+v", opens)
		}
		if m.status != "Too many items to reveal, max 20, selected 21" {
			t.Fatalf("status = %q", m.status)
		}
	})
}

func TestF096SpaceTogglesMultiSelection(t *testing.T) {
	runner := &recordingActionRunner{}
	m := actionEntryFixture(runner, 1)

	updated, _ := m.updateKey(tea.KeyMsg{Type: tea.KeySpace})
	m = updated.(model)
	if !m.multiSelected["/tmp/p/file_0.txt"] {
		t.Fatalf("expected selection after first Space, got %v", m.multiSelected)
	}

	updated, _ = m.updateKey(tea.KeyMsg{Type: tea.KeySpace})
	m = updated.(model)
	if len(m.multiSelected) != 0 {
		t.Fatalf("expected selection cleared after second Space, got %v", m.multiSelected)
	}
}

func TestF097EscCancelsConfirmAndClearsPendingEntrySelection(t *testing.T) {
	runner := &recordingActionRunner{}
	m := actionEntryFixture(runner, 1)
	m.path = t.TempDir()
	target := filepath.Join(m.path, m.entries[0].Name)
	if err := os.WriteFile(target, []byte("fixture"), 0o600); err != nil {
		t.Fatal(err)
	}
	m.entries[0].Path = target

	updated, _ := m.updateKey(tea.KeyMsg{Type: tea.KeySpace})
	m = updated.(model)
	updated, _ = m.updateKey(tea.KeyMsg{Type: tea.KeyBackspace})
	m = updated.(model)
	if !m.deleteConfirm || m.deleteTarget == nil {
		t.Fatalf("expected delete confirm armed, confirm=%v target=%+v", m.deleteConfirm, m.deleteTarget)
	}

	updated, _ = m.updateKey(tea.KeyMsg{Type: tea.KeyEsc})
	m = updated.(model)

	if m.deleteConfirm || m.deleteTarget != nil {
		t.Fatalf("Esc must dismiss confirm: confirm=%v target=%+v", m.deleteConfirm, m.deleteTarget)
	}
	if len(m.multiSelected) != 0 {
		t.Fatalf("Esc must clear pending entry selection, got %v", m.multiSelected)
	}
	if m.status != "Cancelled" {
		t.Fatalf("status = %q, want %q", m.status, "Cancelled")
	}

	// A later Delete may still arm a single-target confirm from the cursor row;
	// it must not resurrect the cancelled pending multi-selection.
	updated, _ = m.updateKey(tea.KeyMsg{Type: tea.KeyBackspace})
	m = updated.(model)
	if len(m.multiSelected) != 0 {
		t.Fatalf("post-cancel Delete leaked pending selection: %v", m.multiSelected)
	}
	if m.deleteConfirm && (m.deleteTarget == nil || m.deleteTarget.Path != target) {
		t.Fatalf("post-cancel confirm target = %+v, want cursor row only", m.deleteTarget)
	}
	opens, previews := runner.snapshot()
	if len(opens) != 0 || len(previews) != 0 {
		t.Fatalf("cancel path must not dispatch actions: opens=%v previews=%v", opens, previews)
	}
}

func TestF097EscCancelsConfirmAndClearsPendingLargeSelection(t *testing.T) {
	runner := &recordingActionRunner{}
	m := actionLargeFixture(runner)
	m.path = t.TempDir()
	target := filepath.Join(m.path, m.largeFiles[0].Name)
	if err := os.WriteFile(target, []byte("fixture"), 0o600); err != nil {
		t.Fatal(err)
	}
	m.largeFiles[0].Path = target

	updated, _ := m.updateKey(tea.KeyMsg{Type: tea.KeySpace})
	m = updated.(model)
	updated, _ = m.updateKey(tea.KeyMsg{Type: tea.KeyDelete})
	m = updated.(model)
	if !m.deleteConfirm || m.deleteTarget == nil {
		t.Fatalf("expected large delete confirm armed, confirm=%v target=%+v", m.deleteConfirm, m.deleteTarget)
	}

	updated, _ = m.updateKey(tea.KeyMsg{Type: tea.KeyEsc})
	m = updated.(model)

	if m.deleteConfirm || m.deleteTarget != nil {
		t.Fatalf("Esc must dismiss large confirm: confirm=%v target=%+v", m.deleteConfirm, m.deleteTarget)
	}
	if len(m.largeMultiSelected) != 0 {
		t.Fatalf("Esc must clear pending large selection, got %v", m.largeMultiSelected)
	}
	if m.status != "Cancelled" {
		t.Fatalf("status = %q, want %q", m.status, "Cancelled")
	}
}

func TestF097ConfirmEnterWithEmptySelectionDoesNotDelete(t *testing.T) {
	runner := &recordingActionRunner{}
	m := actionEntryFixture(runner, 1)
	m.deleteConfirm = true
	m.deleteTarget = nil
	m.multiSelected = map[string]bool{}

	updated, cmd := m.updateKey(tea.KeyMsg{Type: tea.KeyEnter})
	m = updated.(model)

	if m.deleting || cmd != nil {
		t.Fatalf("empty confirm must not start deletion: deleting=%v cmd=%v", m.deleting, cmd != nil)
	}
	if m.status != "Nothing to move to Trash" {
		t.Fatalf("status = %q, want %q", m.status, "Nothing to move to Trash")
	}
}
