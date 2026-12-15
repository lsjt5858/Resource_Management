//go:build darwin

package main

import (
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	tea "github.com/charmbracelet/bubbletea"
)

func f097Fixture(t *testing.T) (model, string) {
	t.Helper()
	t.Setenv("MO_NO_OPLOG", "1")
	root := t.TempDir()
	path := filepath.Join(root, "synthetic.txt")
	if err := os.WriteFile(path, []byte("original"), 0o600); err != nil {
		t.Fatal(err)
	}
	return model{path: root, width: 120, height: 40, entries: []dirEntry{{Name: filepath.Base(path), Path: path, Size: 8, State: scanComplete}}}, path
}

func f097Replace(t *testing.T, path string) {
	t.Helper()
	if err := os.Rename(path, path+".old"); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte("replacement"), 0o600); err != nil {
		t.Fatal(err)
	}
}

func f097Step(m model, key tea.KeyType) (model, tea.Cmd) {
	updated, cmd := m.updateKey(tea.KeyMsg{Type: key})
	return updated.(model), cmd
}

func f097CommandResult(t *testing.T, cmd tea.Cmd) deleteProgressMsg {
	t.Helper()
	if cmd == nil {
		t.Fatal("expected a dispatched command with recording routes")
	}
	batch, ok := cmd().(tea.BatchMsg)
	if !ok || len(batch) < 1 {
		t.Fatal("missing delete command")
	}
	return batch[0]().(deleteProgressMsg)
}

func TestF097IdentityRejectsReplacementBeforeEnter(t *testing.T) {
	m, path := f097Fixture(t)
	m.trashRoutes = []trashRoute{func(string, func() error) error { t.Fatal("must not call any route"); return nil }}
	m, _ = f097Step(m, tea.KeyDelete)
	if !m.deleteConfirm || !strings.Contains(m.View(), "Press Enter to confirm") {
		t.Fatal("valid target did not open original prompt")
	}
	f097Replace(t, path)
	m, cmd := f097Step(m, tea.KeyEnter)
	if cmd != nil || m.deleting || m.deleteConfirm || m.deleteIdentities != nil {
		t.Fatal("modified target remained armed")
	}
}

func TestF097IdentityRejectsReplacementAfterEnterBeforeAction(t *testing.T) {
	m, path := f097Fixture(t)
	m.trashRoutes = []trashRoute{func(string, func() error) error { t.Fatal("must not call any route"); return nil }}
	m, _ = f097Step(m, tea.KeyBackspace)
	m, cmd := f097Step(m, tea.KeyEnter)
	if !m.deleting {
		t.Fatal("unchanged target did not reach command scheduling")
	}
	f097Replace(t, path)
	result := f097CommandResult(t, cmd)
	if result.err == nil || result.count != 0 || !strings.Contains(result.err.Error(), "target changed") {
		t.Fatalf("expected refusal, got %+v", result)
	}
}

func TestF097IdentityAllowsUnchangedTargetAndRechecksFallback(t *testing.T) {
	for _, replace := range []bool{false, true} {
		t.Run(map[bool]string{false: "same", true: "replaced"}[replace], func(t *testing.T) {
			m, path := f097Fixture(t)
			var calls []string
			m.trashRoutes = []trashRoute{
				func(p string, verify func() error) error {
					calls = append(calls, "first")
					if err := verify(); err != nil || p != path {
						t.Fatalf("first route received wrong identity: %q, %v", p, err)
					}
					if replace {
						f097Replace(t, p)
					}
					return errors.New("synthetic first-route failure")
				},
				func(_ string, verify func() error) error {
					calls = append(calls, "second")
					return verify()
				},
			}
			m, _ = f097Step(m, tea.KeyDelete)
			_, cmd := f097Step(m, tea.KeyEnter)
			res := f097CommandResult(t, cmd)
			if replace {
				if res.err == nil || res.count != 0 || !reflect.DeepEqual(calls, []string{"first"}) {
					t.Fatalf("replacement leaked into fallback: %+v calls %v", res, calls)
				}
			} else if res.err != nil || res.count != 1 || !reflect.DeepEqual(calls, []string{"first", "second"}) {
				t.Fatalf("unchanged target did not reach fallback: %+v calls %v", res, calls)
			}
		})
	}
}

func TestF097IdentityBindsMultiSelectionAndParent(t *testing.T) {
	m, path := f097Fixture(t)
	other := filepath.Join(m.path, "other.txt")
	if err := os.WriteFile(other, []byte("other"), 0o600); err != nil {
		t.Fatal(err)
	}
	m.entries = append(m.entries, dirEntry{Name: filepath.Base(other), Path: other, State: scanComplete})
	m.multiSelected = map[string]bool{path: true, other: true}
	m, _ = f097Step(m, tea.KeyDelete)
	if len(m.deleteIdentities) != 2 {
		t.Fatal("multi confirmation not bound to both targets")
	}
	delete(m.multiSelected, other)
	_, cmd := f097Step(m, tea.KeyEnter)
	if cmd != nil {
		t.Fatal("subset of previously confirmed paths leaked through")
	}

	root := t.TempDir()
	first := filepath.Join(root, "one")
	second := filepath.Join(root, "two")
	for _, dir := range []string{first, second} {
		if err := os.Mkdir(dir, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	bare := filepath.Join(first, "f")
	if err := os.WriteFile(bare, []byte("exact same inode under two parents"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Link(bare, filepath.Join(second, "f")); err != nil {
		t.Fatal(err)
	}
	alias := filepath.Join(root, "alias")
	if err := os.Symlink(first, alias); err != nil {
		t.Fatal(err)
	}
	linkPath := filepath.Join(alias, "f")
	identity, err := inspectTrashIdentity(linkPath)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(alias, alias+".old"); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(second, alias); err != nil {
		t.Fatal(err)
	}
	if err := identity.verify(linkPath); err == nil {
		t.Fatal("changed parent was accepted because target inode matched")
	}
}

func TestF097NoAuthExcludesAndGuardsFinderFallback(t *testing.T) {
	for _, mode := range []string{"default", "MOLE_TEST_NO_AUTH", "MOLE_TEST_MODE"} {
		t.Run(mode, func(t *testing.T) {
			t.Setenv("MOLE_TEST_NO_AUTH", "")
			t.Setenv("MOLE_TEST_MODE", "")
			want := []trashRoute{trashViaBinary, trashViaFilesystem}
			if mode == "default" {
				want = append(want, trashViaFinder)
			} else {
				t.Setenv(mode, "1")
			}
			got := defaultTrashRoutes()
			if len(got) != len(want) {
				t.Fatalf("unexpected number of routes: %d, want %d", len(got), len(want))
			}
			for i := range want {
				if reflect.ValueOf(got[i]).Pointer() != reflect.ValueOf(want[i]).Pointer() {
					t.Fatalf("unexpected route at index %d", i)
				}
			}
			if mode != "default" {
				// No fixture is moved. A refusal must occur before verifying or
				// invoking any AppleScript with the supplied path.
				err := trashViaFinder(filepath.Join(t.TempDir(), "synthetic.txt"), func() error {
					t.Fatal("Finder fallback ran verification despite no-auth mode")
					return nil
				})
				if err == nil || !strings.Contains(err.Error(), "disabled in no-auth mode") {
					t.Fatalf("Finder fallback did not refuse: %v", err)
				}
			}
		})
	}
}

func TestF096QuickLookCommandUsesFixedBackendForRegularFile(t *testing.T) {
	root := t.TempDir()
	path := filepath.Join(root, "quoted ' and spaced.txt")
	if err := os.WriteFile(path, []byte("fixture"), 0o600); err != nil {
		t.Fatal(err)
	}
	cmd, err := quickLookCommand(path)
	if err != nil || cmd.Path != "/usr/bin/qlmanage" || !reflect.DeepEqual(cmd.Args, []string{"/usr/bin/qlmanage", "-p", path}) {
		t.Fatalf("incorrect Quick Look command: %v %v", cmd, err)
	}
	link := filepath.Join(root, "preview-link")
	if err := os.Symlink(path, link); err != nil {
		t.Fatal(err)
	}
	for _, invalid := range []string{root, link, "relative", filepath.Join(root, "missing"), root + "/../escape"} {
		if _, err := quickLookCommand(invalid); err == nil {
			t.Errorf("unexpected preview for %q", invalid)
		}
	}
}
