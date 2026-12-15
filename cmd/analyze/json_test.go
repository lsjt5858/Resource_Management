//go:build darwin

package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestPerformScanForJSONIncludesAllEntriesAndLargeFiles(t *testing.T) {
	root := t.TempDir()

	totalFiles := maxEntries + 6
	for i := 0; i < totalFiles-1; i++ {
		path := filepath.Join(root, fmt.Sprintf("small-%02d.txt", i))
		if err := os.WriteFile(path, []byte("x"), 0o644); err != nil {
			t.Fatalf("write small file %d: %v", i, err)
		}
	}

	hugeFile := filepath.Join(root, "huge.bin")
	if err := os.WriteFile(hugeFile, make([]byte, 2<<20), 0o644); err != nil {
		t.Fatalf("write huge file: %v", err)
	}

	result := performScanForJSON(root, false)

	if result.Overview {
		t.Fatalf("expected non-overview JSON result")
	}
	if got := len(result.Entries); got != totalFiles {
		t.Fatalf("expected %d entries, got %d", totalFiles, got)
	}
	if result.TotalFiles != int64(totalFiles) {
		t.Fatalf("expected %d total files, got %d", totalFiles, result.TotalFiles)
	}
	if len(result.LargeFiles) == 0 {
		t.Fatalf("expected large_files to include the large file")
	}

	foundHuge := false
	for _, file := range result.LargeFiles {
		if file.Name == "huge.bin" && file.Path == hugeFile {
			foundHuge = true
			break
		}
	}
	if !foundHuge {
		t.Fatalf("expected huge.bin in large_files, got %#v", result.LargeFiles)
	}
}

func TestPerformScanForJSONCountsFilesInsideFoldedDirectories(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	scanJSON := func(path string) jsonOutput { return performScanForJSON(path, false) }

	t.Run("folded directory alongside regular file and nested folded directory", func(t *testing.T) {
		root := t.TempDir()
		if err := os.WriteFile(filepath.Join(root, "README.md"), []byte("hello"), 0o644); err != nil {
			t.Fatal(err)
		}
		nm := filepath.Join(root, "node_modules", "pkg")
		if err := os.MkdirAll(nm, 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(nm, "a.bin"), make([]byte, 8192), 0o644); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(nm, "b.bin"), make([]byte, 8192), 0o644); err != nil {
			t.Fatal(err)
		}
		nested := filepath.Join(root, "packages", "app", "node_modules")
		if err := os.MkdirAll(nested, 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(nested, "c.bin"), make([]byte, 8192), 0o644); err != nil {
			t.Fatal(err)
		}

		result := scanJSON(root)
		if result.ScanStatus != scanComplete {
			t.Fatalf("scan_status = %q, want %q", result.ScanStatus, scanComplete)
		}
		if result.TotalSize <= 0 {
			t.Fatalf("total_size = %d, want > 0", result.TotalSize)
		}
		if result.TotalFiles != 4 {
			t.Fatalf("total_files = %d, want 4 (README.md + 3 files under node_modules)", result.TotalFiles)
		}
		// Persist and reload from disk cache to verify cached TotalFiles matches.
		var filesScanned, dirsScanned, bytesScanned int64
		var currentPath atomic.Value
		currentPath.Store("")
		scanned, err := scanPathConcurrentAllEntries(context.Background(), root, &filesScanned, &dirsScanned, &bytesScanned, &currentPath)
		if err != nil {
			t.Fatal(err)
		}
		if err := saveCacheToDisk(root, scanned); err != nil {
			t.Fatal(err)
		}
		cached, err := loadCacheFromDisk(root)
		if err != nil {
			t.Fatalf("loadCacheFromDisk() error = %v", err)
		}
		if cached.TotalFiles != 4 {
			t.Fatalf("cached TotalFiles = %d, want 4", cached.TotalFiles)
		}
		if cacheSchemaVersion <= 16 {
			t.Fatalf("cacheSchemaVersion = %d, want > 16 to invalidate pre-fix caches", cacheSchemaVersion)
		}
	})

	t.Run("folded and direct scans count a symlink the same way", func(t *testing.T) {
		root := t.TempDir()
		nm := filepath.Join(root, "node_modules")
		if err := os.MkdirAll(nm, 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(nm, "a.bin"), make([]byte, 4096), 0o644); err != nil {
			t.Fatal(err)
		}
		if err := os.Symlink("a.bin", filepath.Join(nm, "link")); err != nil {
			t.Fatal(err)
		}

		folded := scanJSON(root)
		direct := scanJSON(nm)
		if folded.TotalFiles != direct.TotalFiles || folded.TotalFiles != 1 {
			t.Fatalf("total_files through parent = %d, direct = %d, want 1 for both", folded.TotalFiles, direct.TotalFiles)
		}
	})

	t.Run("folded directory only still emits non-zero total_files in JSON", func(t *testing.T) {
		root := t.TempDir()
		nm := filepath.Join(root, "node_modules")
		if err := os.MkdirAll(nm, 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(nm, "a.bin"), make([]byte, 4096), 0o644); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(nm, "b.bin"), make([]byte, 4096), 0o644); err != nil {
			t.Fatal(err)
		}

		raw, err := json.Marshal(scanJSON(root))
		if err != nil {
			t.Fatal(err)
		}
		var decoded map[string]any
		if err := json.Unmarshal(raw, &decoded); err != nil {
			t.Fatal(err)
		}
		gotFiles, ok := decoded["total_files"].(float64)
		if !ok || int64(gotFiles) != 2 {
			t.Fatalf("JSON total_files = %v (present=%v), want 2; raw=%s", decoded["total_files"], ok, string(raw))
		}
	})
}

func TestJSONEntriesFromDirEntriesIncludesMetadata(t *testing.T) {
	oldAccess := time.Now().AddDate(0, 0, -120)

	entries := jsonEntriesFromDirEntries([]dirEntry{
		{
			Name:       "old.bin",
			Path:       "/tmp/old.bin",
			Size:       42,
			IsDir:      false,
			LastAccess: oldAccess,
		},
		{
			Name:  "node_modules",
			Path:  "/tmp/project/node_modules",
			Size:  128,
			IsDir: true,
		},
	}, false, nil)

	if entries[0].LastAccess == "" {
		t.Fatalf("expected last_access to be populated")
	}
	if entries[1].Cleanable != true {
		t.Fatalf("expected node_modules entry to be marked cleanable")
	}
}

func TestJSONEntriesCarryModifiedAtSeparatelyFromAccessTime(t *testing.T) {
	mod := time.Date(2024, 3, 4, 5, 6, 7, 0, time.UTC)
	access := mod.Add(-time.Hour)

	entries := jsonEntriesFromDirEntries([]dirEntry{
		{
			Name:       "old.bin",
			Path:       "/tmp/old.bin",
			Size:       42,
			IsDir:      false,
			LastAccess: access,
			ModTime:    mod,
		},
		{
			Name:  "node_modules",
			Path:  "/tmp/project/node_modules",
			Size:  128,
			IsDir: true,
		},
	}, false, nil)

	if entries[0].ModifiedAt == "" {
		t.Fatal("expected modified_at to be populated")
	}
	parsed, err := time.Parse(time.RFC3339, entries[0].ModifiedAt)
	if err != nil {
		t.Fatalf("modified_at %q is not RFC3339: %v", entries[0].ModifiedAt, err)
	}
	if !parsed.Equal(mod) {
		t.Fatalf("modtime %v, want %v", parsed, mod)
	}
	if entries[0].LastAccess == entries[0].ModifiedAt {
		t.Fatal("modified_at must stay distinct from last_access (access time)")
	}

	// A zero ModTime (aggregate directory row, partial/unavailable, or metadata
	// without a mtime) omits the field instead of emitting the Unix epoch.
	raw, err := json.Marshal(entries[1])
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(raw), "modified_at") {
		t.Fatalf("zero ModTime must omit modified_at, raw=%s", raw)
	}
}

func TestJSONEntriesFromDirEntriesMarksOverviewInsights(t *testing.T) {
	entry := dirEntry{
		Name:  "Old Downloads (90d+)",
		Path:  "/tmp/test-home/Downloads",
		Size:  256,
		IsDir: true,
	}

	entries := jsonEntriesFromDirEntries([]dirEntry{entry}, true, map[string]bool{
		entry.Path: true,
	})

	if len(entries) != 1 {
		t.Fatalf("expected one entry, got %d", len(entries))
	}
	if !entries[0].Insight {
		t.Fatalf("expected entry to be marked as insight")
	}
}

func TestPerformOverviewScanForJSONSchemaWithInjectedEntries(t *testing.T) {
	root := t.TempDir()
	payload := filepath.Join(root, "payload")
	if err := os.WriteFile(payload, []byte("overview"), 0o644); err != nil {
		t.Fatalf("write overview payload: %v", err)
	}

	result := performOverviewScanForJSONWithEntries("/", nil, []dirEntry{{
		Name:  "Fixture",
		Path:  root,
		IsDir: true,
		Size:  -1,
	}})

	if result.Path != "/" || !result.Overview {
		t.Fatalf("unexpected overview identity: path=%q overview=%v", result.Path, result.Overview)
	}
	if result.Entries == nil {
		t.Fatal("overview entries must be a JSON list, not nil")
	}
	if result.TotalSize <= 0 {
		t.Fatalf("expected measured overview size, got %d", result.TotalSize)
	}
}

func TestOverviewJSONTotalCountsCoveredRowsOnce(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	resetOverviewSnapshotForTest()
	t.Cleanup(resetOverviewSnapshotForTest)

	library := filepath.Join(home, "Library")
	docker := filepath.Join(library, "Containers", "com.docker.docker", "Data")
	sibling := filepath.Join(home, "Library-Archive")
	rows := []dirEntry{
		{Name: "Home", Path: home, IsDir: true},
		{Name: "User Library", Path: library, IsDir: true},
		{Name: "Docker Data", Path: docker, IsDir: true},
		{Name: "Library Archive", Path: sibling, IsDir: true},
	}
	// Seed the same measurements that an overview scan would reuse.
	for index, size := range []int64{300, 200, 50, 20} {
		if err := storeOverviewSize(rows[index].Path, size); err != nil {
			t.Fatal(err)
		}
	}

	result := performOverviewScanForJSONWithEntries("/", rows[2:3], rows)
	if len(result.Entries) != len(rows) || result.TotalSize != 500 {
		t.Fatalf("expected all four rows and total_size 500, got %+v", result)
	}
	withoutLibrary := performOverviewScanForJSONWithEntries("/", rows[2:3], []dirEntry{rows[0], rows[2]})
	if len(withoutLibrary.Entries) != 2 || withoutLibrary.TotalSize != 350 {
		t.Fatalf("expected Docker to count when Library is absent, got %+v", withoutLibrary)
	}
}

func TestWriteJSONResultsSinglePathPrettyAndMultiPathJSONL(t *testing.T) {
	first := t.TempDir()
	second := t.TempDir()
	if err := os.WriteFile(filepath.Join(first, "a.txt"), []byte("alpha"), 0o644); err != nil {
		t.Fatalf("write a.txt: %v", err)
	}
	if err := os.WriteFile(filepath.Join(second, "b.txt"), []byte("beta-data"), 0o644); err != nil {
		t.Fatalf("write b.txt: %v", err)
	}

	var singleBuf bytes.Buffer
	if err := writeJSONResults(&singleBuf, []string{first}, false); err != nil {
		t.Fatalf("writeJSONResults single: %v", err)
	}
	if !strings.Contains(singleBuf.String(), "\n  \"path\":") {
		t.Fatalf("single-path output should stay pretty-printed, got:\n%s", singleBuf.String())
	}
	var singleRaw map[string]any
	if err := json.Unmarshal(singleBuf.Bytes(), &singleRaw); err != nil {
		t.Fatalf("unmarshal single JSON: %v", err)
	}
	if _, ok := singleRaw["duration_ms"]; !ok {
		t.Fatalf("single JSON missing duration_ms: %#v", singleRaw)
	}

	var multiBuf bytes.Buffer
	if err := writeJSONResults(&multiBuf, []string{first, second}, false); err != nil {
		t.Fatalf("writeJSONResults multi: %v", err)
	}
	lines := strings.Split(strings.TrimSpace(multiBuf.String()), "\n")
	if len(lines) != 2 {
		t.Fatalf("expected 2 JSONL lines, got %d:\n%s", len(lines), multiBuf.String())
	}
	wantPaths := []string{first, second}
	for i, line := range lines {
		var rec struct {
			ScanStatus string `json:"scan_status"`
			Path       string `json:"path"`
			Overview   bool   `json:"overview"`
			DurationMs int64  `json:"duration_ms"`
		}
		if err := json.Unmarshal([]byte(line), &rec); err != nil {
			t.Fatalf("line %d invalid JSON: %v\nline=%s", i, err, line)
		}
		if rec.ScanStatus != "complete" {
			t.Errorf("line %d scan_status = %q, want complete", i, rec.ScanStatus)
		}
		if rec.Path != wantPaths[i] {
			t.Errorf("line %d path = %q, want %q", i, rec.Path, wantPaths[i])
		}
		if rec.Overview {
			t.Errorf("line %d overview = true, want false", i)
		}
		if rec.DurationMs < 0 {
			t.Errorf("line %d duration_ms = %d, want >= 0", i, rec.DurationMs)
		}
	}
}

// A multi-path JSONL run used to stop at the first path that failed, so
// `--json A missing B` printed one line and never scanned B. Every target now
// gets one line, a failed one carries its path and error, and the run still
// reports failure at the end.
func TestWriteJSONResultsMultiPathKeepsScanningAfterAFailedTarget(t *testing.T) {
	first := t.TempDir()
	third := t.TempDir()
	missing := filepath.Join(t.TempDir(), "missing")
	if err := os.WriteFile(filepath.Join(first, "a.txt"), []byte("alpha"), 0o644); err != nil {
		t.Fatalf("write a.txt: %v", err)
	}
	if err := os.WriteFile(filepath.Join(third, "c.txt"), []byte("gamma"), 0o644); err != nil {
		t.Fatalf("write c.txt: %v", err)
	}

	var buf bytes.Buffer
	err := writeJSONResults(&buf, []string{first, missing, third}, false)
	if err == nil {
		t.Fatal("writeJSONResults returned nil, want an error so the run exits nonzero")
	}

	lines := strings.Split(strings.TrimSpace(buf.String()), "\n")
	if len(lines) != 3 {
		t.Fatalf("expected 3 JSONL lines, got %d:\n%s", len(lines), buf.String())
	}

	wantPaths := map[int]string{0: first, 2: third}
	for i, want := range wantPaths {
		var rec map[string]any
		if err := json.Unmarshal([]byte(lines[i]), &rec); err != nil {
			t.Fatalf("line %d invalid JSON: %v\nline=%s", i, err, lines[i])
		}
		if _, hasErr := rec["error"]; hasErr {
			t.Errorf("line %d is a successful scan but carries an error: %s", i, lines[i])
		}
		if rec["scan_status"] != "complete" {
			t.Errorf("line %d scan_status = %v, want complete", i, rec["scan_status"])
		}
		if rec["path"] != want {
			t.Errorf("line %d path = %v, want %s", i, rec["path"], want)
		}
	}

	var failed map[string]any
	if err := json.Unmarshal([]byte(lines[1]), &failed); err != nil {
		t.Fatalf("error line invalid JSON: %v\nline=%s", err, lines[1])
	}
	if len(failed) != 2 {
		t.Errorf("error record = %s, want exactly path and error", lines[1])
	}
	if failed["path"] != missing {
		t.Errorf("error record path = %v, want %s", failed["path"], missing)
	}
	if msg, _ := failed["error"].(string); msg == "" {
		t.Errorf("error record has no error string: %s", lines[1])
	}
}

// A single target keeps today's contract: nothing on stdout, the error goes
// back to runJSONMode for stderr and exit 1.
func TestWriteJSONResultsSinglePathFailureWritesNothing(t *testing.T) {
	missing := filepath.Join(t.TempDir(), "missing")

	var buf bytes.Buffer
	err := writeJSONResults(&buf, []string{missing}, false)
	if err == nil {
		t.Fatal("writeJSONResults returned nil for a missing single path")
	}
	if !strings.HasPrefix(err.Error(), "failed to scan directory: ") {
		t.Errorf("error = %q, want the failed to scan directory prefix", err)
	}
	if buf.Len() != 0 {
		t.Errorf("stdout = %q, want empty for a failed single target", buf.String())
	}
}

// Large-file metadata mirrors entries: last_access and modified_at stay distinct,
// and zero times omit both fields instead of emitting the Unix epoch.
func TestJSONFileEntriesCarryAccessAndModifiedAt(t *testing.T) {
	mod := time.Date(2024, 3, 4, 5, 6, 7, 0, time.UTC)
	access := mod.Add(-time.Hour)

	files := jsonFileEntriesFromFileEntries([]fileEntry{
		{Name: "old.bin", Path: "/tmp/old.bin", Size: 42, LastAccess: access, ModTime: mod},
		{Name: "plain.bin", Path: "/tmp/plain.bin", Size: 16},
	})

	if files[0].ModifiedAt == "" || files[0].LastAccess == "" {
		t.Fatal("expected last_access and modified_at to be populated")
	}
	parsedMod, err := time.Parse(time.RFC3339, files[0].ModifiedAt)
	if err != nil {
		t.Fatalf("modified_at %q is not RFC3339: %v", files[0].ModifiedAt, err)
	}
	if !parsedMod.Equal(mod) {
		t.Fatalf("modtime %v, want %v", parsedMod, mod)
	}
	if files[0].LastAccess == files[0].ModifiedAt {
		t.Fatal("modified_at must stay distinct from last_access (access time)")
	}

	raw, err := json.Marshal(files[1])
	if err != nil {
		t.Fatal(err)
	}
	for _, omitted := range []string{"last_access", "modified_at"} {
		if strings.Contains(string(raw), omitted) {
			t.Fatalf("zero times must omit %s, raw=%s", omitted, raw)
		}
	}
}

// A real isolated scan records the large file's recorded access and modification
// times on the large_files row; the times round-trip as RFC3339.
func TestPerformScanJSONLargeFilesRecordAccessAndModTime(t *testing.T) {
	root := t.TempDir()
	oldMod := time.Date(2023, 1, 2, 3, 4, 5, 0, time.UTC)
	// Distinct timestamps that stayed stable in the isolated fixture let us
	// check that the scanner records each field independently.
	oldAccess := oldMod.Add(time.Hour)

	hugeFile := filepath.Join(root, "huge.bin")
	if err := os.WriteFile(hugeFile, make([]byte, 2<<20), 0o644); err != nil {
		t.Fatalf("write huge file: %v", err)
	}
	if err := os.Chtimes(hugeFile, oldAccess, oldMod); err != nil {
		t.Fatalf("utimes: %v", err)
	}

	result := performScanForJSON(root, false)
	var found *jsonFileEntry
	for i := range result.LargeFiles {
		if result.LargeFiles[i].Path == hugeFile {
			found = &result.LargeFiles[i]
			break
		}
	}
	if found == nil {
		t.Fatalf("expected huge.bin in large_files, got %#v", result.LargeFiles)
	}

	if found.ModifiedAt == "" || found.LastAccess == "" {
		t.Fatalf("large file must carry recorded times, got %+v", found)
	}
	gotMod, err := time.Parse(time.RFC3339, found.ModifiedAt)
	if err != nil {
		t.Fatalf("modified_at %q is not RFC3339: %v", found.ModifiedAt, err)
	}
	gotAccess, err := time.Parse(time.RFC3339, found.LastAccess)
	if err != nil {
		t.Fatalf("last_access %q is not RFC3339: %v", found.LastAccess, err)
	}
	if !gotMod.Equal(oldMod) {
		t.Fatalf("modtime %v, want %v", gotMod, oldMod)
	}
	if !gotAccess.Equal(oldAccess) {
		t.Fatalf("access %v, want %v", gotAccess, oldAccess)
	}
}

// Real APFS fixture: an old file whose recorded access and modification are
// both more than 365 days old, and a recent file recorded within the last day.
// For this controlled pair, write equal timestamps and assert the recorded
// fixture values (not an ordering rule between filesystem timestamps).
// The stale/recent classification itself lives in the Swift age evaluator.
func TestPerformScanLargeFilesRecordRealStaleAndRecentTimes(t *testing.T) {
	root := t.TempDir()
	reference := time.Now()
	stale := reference.Add(-400 * 24 * time.Hour)
	recent := reference.Add(-24 * time.Hour)

	writeFixture := func(name string, at, mt time.Time) {
		p := filepath.Join(root, name)
		if err := os.WriteFile(p, make([]byte, 2<<20), 0o644); err != nil {
			t.Fatalf("write %s: %v", name, err)
		}
		if err := os.Chtimes(p, at, mt); err != nil {
			t.Fatalf("utimes %s: %v", name, err)
		}
	}
	writeFixture("old-archive.bin", stale, stale)
	writeFixture("recent-build.bin", recent, recent)
	if err := os.WriteFile(filepath.Join(root, "small.txt"), make([]byte, 1024), 0o644); err != nil {
		t.Fatalf("write small.txt: %v", err)
	}

	result := performScanForJSON(root, false)
	byPath := make(map[string]jsonFileEntry, len(result.LargeFiles))
	for i := range result.LargeFiles {
		byPath[result.LargeFiles[i].Path] = result.LargeFiles[i]
	}

	parseRow := func(name string) (access, modified time.Time, ok bool) {
		row, hit := byPath[filepath.Join(root, name)]
		if !hit {
			t.Errorf("expected %s in large_files, got %+v", name, result.LargeFiles)
			return time.Time{}, time.Time{}, false
		}
		if row.LastAccess == "" || row.ModifiedAt == "" {
			t.Errorf("%s must carry recorded times, got %+v", name, row)
			return time.Time{}, time.Time{}, false
		}
		a, errA := time.Parse(time.RFC3339, row.LastAccess)
		m, errM := time.Parse(time.RFC3339, row.ModifiedAt)
		if errA != nil || errM != nil {
			t.Errorf("%s times not RFC3339: access=%q mod=%q", name, row.LastAccess, row.ModifiedAt)
			return time.Time{}, time.Time{}, false
		}
		return a, m, true
	}

	cutoff := reference.Add(-365 * 24 * time.Hour)
	oldAccess, oldMod, oldOK := parseRow("old-archive.bin")
	recentAccess, recentMod, recentOK := parseRow("recent-build.bin")
	if oldOK {
		if !oldAccess.Before(cutoff) || !oldMod.Before(cutoff) {
			t.Errorf("old file newest record %v/%v must predate 365-day cutoff %v", oldAccess, oldMod, cutoff)
		}
		if !oldAccess.Equal(stale.Truncate(time.Second)) || !oldMod.Equal(stale.Truncate(time.Second)) {
			t.Errorf("old fixture changed: access %v, modified %v, want %v at JSON precision", oldAccess, oldMod, stale)
		}
	}
	if recentOK && (recentAccess.Before(cutoff) || recentMod.Before(cutoff)) {
		t.Errorf("recent file record %v/%v must be within 365 days of %v", recentAccess, recentMod, reference)
	}

	for _, row := range result.LargeFiles {
		if row.Size < 1<<20 {
			t.Errorf("small file leaked into large_files: %+v", row)
		}
	}
}
