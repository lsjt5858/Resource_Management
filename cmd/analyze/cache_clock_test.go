package main

import (
	"bytes"
	"encoding/gob"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestStampWithinTreatsFutureStampAsExpired(t *testing.T) {
	now := time.Now()
	cases := []struct {
		name  string
		stamp time.Time
		want  bool
	}{
		{"fresh", now.Add(-time.Hour), true},
		{"just stamped", now, true},
		{"expired", now.Add(-48 * time.Hour), false},
		{"future", now.Add(time.Hour), false},
	}
	for _, tc := range cases {
		if got := stampWithin(now, tc.stamp, 24*time.Hour); got != tc.want {
			t.Errorf("%s: stampWithin = %v, want %v", tc.name, got, tc.want)
		}
	}
}

func TestOverviewSnapshotFromTheFutureIsNotServed(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	resetOverviewSnapshotForTest()

	storePath, err := getOverviewSizeStorePath()
	if err != nil {
		t.Fatalf("getOverviewSizeStorePath: %v", err)
	}
	seeded := map[string]overviewSizeSnapshot{
		"/future": {Size: 1 << 20, Updated: time.Now().Add(24 * time.Hour), SchemaVersion: cacheSchemaVersion},
	}
	data, err := json.Marshal(seeded)
	if err != nil {
		t.Fatalf("marshal seed: %v", err)
	}
	if err := os.WriteFile(storePath, data, 0o644); err != nil {
		t.Fatalf("write seed: %v", err)
	}

	if _, err := loadStoredOverviewSize("/future"); err == nil {
		t.Fatalf("a snapshot stamped in the future must read as expired")
	}
}

func TestScanCacheFromTheFutureIsNotServed(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)

	target := filepath.Join(home, "future-cache-target")
	if err := os.MkdirAll(target, 0o755); err != nil {
		t.Fatalf("create target: %v", err)
	}
	if err := saveCacheToDisk(target, scanResult{TotalSize: 9, TotalFiles: 3}); err != nil {
		t.Fatalf("saveCacheToDisk: %v", err)
	}
	cachePath, err := getCachePath(target)
	if err != nil {
		t.Fatalf("getCachePath: %v", err)
	}
	file, err := os.Open(cachePath)
	if err != nil {
		t.Fatalf("open cache: %v", err)
	}
	var entry cacheEntry
	if err := gob.NewDecoder(file).Decode(&entry); err != nil {
		t.Fatalf("decode cache: %v", err)
	}
	_ = file.Close()
	entry.ScanTime = time.Now().Add(24 * time.Hour)
	f, err := os.Create(cachePath)
	if err != nil {
		t.Fatalf("rewrite cache: %v", err)
	}
	if err := gob.NewEncoder(f).Encode(&entry); err != nil {
		t.Fatalf("encode cache: %v", err)
	}
	_ = f.Close()
	if err := os.Chtimes(target, time.Now().Add(-time.Hour), time.Now().Add(-time.Hour)); err != nil {
		t.Fatalf("chtimes target: %v", err)
	}

	if _, err := loadStaleCacheFromDisk(target); err == nil {
		t.Fatalf("a scan stamped in the future must not serve first paint")
	}
	if _, err := loadCacheFromDisk(target); err == nil {
		t.Fatalf("a scan stamped in the future must not count as current")
	}
}

// Large-file times ride the directory cache; the gob round trip must preserve
// them. A legacy cache written before these fields existed decodes them as zero
// (omitted on JSON output), which stays backward compatible.
func TestCacheGobRoundTripPreservesLargeFileTimes(t *testing.T) {
	mod := time.Date(2023, 5, 6, 7, 8, 9, 0, time.UTC)
	access := mod.Add(-time.Hour)
	entry := cacheEntry{
		State:        scanComplete,
		LargeFiles:   []fileEntry{{Name: "old.bin", Path: "/tmp/old.bin", Size: 42, LastAccess: access, ModTime: mod}},
		ModTime:      time.Now(),
		ScanTime:     time.Now(),
		SchemaVersion: cacheSchemaVersion,
	}

	var buf bytes.Buffer
	if err := gob.NewEncoder(&buf).Encode(entry); err != nil {
		t.Fatalf("encode cache: %v", err)
	}
	var decoded cacheEntry
	if err := gob.NewDecoder(&buf).Decode(&decoded); err != nil {
		t.Fatalf("decode cache: %v", err)
	}
	if len(decoded.LargeFiles) != 1 {
		t.Fatalf("large files = %d, want 1", len(decoded.LargeFiles))
	}
	got := decoded.LargeFiles[0]
	if !got.ModTime.Equal(mod) || !got.LastAccess.Equal(access) {
		t.Fatalf("round-trip times: mod=%v access=%v, want mod=%v access=%v", got.ModTime, got.LastAccess, mod, access)
	}

	// Legacy rows without recorded times stay zero; JSON omits the fields.
	legacy := fileEntry{Name: "plain.bin", Path: "/tmp/plain.bin", Size: 16}
	raw, err := json.Marshal(jsonFileEntriesFromFileEntries([]fileEntry{legacy}))
	if err != nil {
		t.Fatal(err)
	}
	for _, omitted := range []string{"last_access", "modified_at"} {
		if strings.Contains(string(raw), omitted) {
			t.Fatalf("legacy zero-time row must omit %s, raw=%s", omitted, raw)
		}
	}
}
