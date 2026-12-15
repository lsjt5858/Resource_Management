//go:build darwin

package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"
)

// fileDigest returns the SHA-256 of an on-disk cache entry, so a guard refusal
// can be checked byte-for-byte instead of by filename.
func fileDigest(t *testing.T, path string) string {
	t.Helper()
	f, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		t.Fatal(err)
	}
	return hex.EncodeToString(h.Sum(nil))
}

// F094: a transient partial result must not overwrite a seeded complete
// directory cache. The good entry is first written through the production save
// path, then a transient result is pushed through the same publication guard;
// the cache file digest and decoded value must survive unchanged.
func TestTransientResultDoesNotOverwriteSeededGoodDirectoryCache(t *testing.T) {
	home := scanHome(t)
	t.Setenv("HOME", home)
	root := filepath.Join(home, "root")
	writeFileWithSize(t, filepath.Join(root, "a.dat"), 64*1024)
	writeFileWithSize(t, filepath.Join(root, "b.dat"), 64*1024)

	var files, dirs, bytes int64
	current := &atomic.Value{}
	current.Store("")
	good, err := scanPathConcurrent(context.Background(), root, &files, &dirs, &bytes, current)
	if err != nil {
		t.Fatal(err)
	}
	if good.State != scanComplete {
		t.Fatalf("seed scan state = %s", good.State)
	}

	if err := saveCacheToDiskWithOptions(newScanPublication(context.Background(), nil), root, good, false); err != nil {
		t.Fatal(err)
	}
	cachePath, err := getCachePath(root)
	if err != nil {
		t.Fatal(err)
	}
	beforeDigest := fileDigest(t, cachePath)
	before, err := loadCacheFromDisk(root)
	if err != nil {
		t.Fatal(err)
	}

	// Transient (non-permission) partial: the guard must refuse persistence.
	transient := good
	transient.State = scanPartial
	transient.transientFailure = true
	transient.TotalSize = good.TotalSize / 2
	if err := saveCacheToDiskWithOptions(newScanPublication(context.Background(), nil), root, transient, true); err != nil {
		t.Fatal(err)
	}

	afterDigest := fileDigest(t, cachePath)
	if afterDigest != beforeDigest {
		t.Fatalf("transient scan overwrote good cache: digest %s -> %s", beforeDigest, afterDigest)
	}
	after, err := loadCacheFromDisk(root)
	if err != nil {
		t.Fatal(err)
	}
	if after.State != scanComplete || after.TotalSize != before.TotalSize {
		t.Fatalf("good cache replaced by transient partial: %+v", after)
	}
}

// F094: a timed-out or canceled overview measurement must not overwrite a
// seeded complete overview snapshot. The snapshot is seeded through the
// production store path; the du stub outlasts the shortened deadline so the
// real DeadlineExceeded (and a canceled context) flows through the production
// measurement + publication guard. The stored value and state must survive.
func TestTimeoutAndCancelDoNotOverwriteSeededOverviewSnapshot(t *testing.T) {
	home := scanHome(t)
	t.Setenv("HOME", home)
	resetOverviewSnapshotForTest()
	t.Cleanup(resetOverviewSnapshotForTest)
	root := filepath.Join(home, "root")
	writeFileWithSize(t, filepath.Join(root, "a.dat"), 64*1024)

	const goodSize = 64 * 1024
	if err := storeOverviewSize(root, goodSize); err != nil {
		t.Fatal(err)
	}

	stubDir := t.TempDir()
	stub := filepath.Join(stubDir, "du")
	if err := os.WriteFile(stub, []byte("#!/bin/sh\nsleep 0.4\necho 8\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	useDuStub(t, stub)
	prev := overviewDuTimeout
	overviewDuTimeout = 100 * time.Millisecond
	t.Cleanup(func() { overviewDuTimeout = prev })

	_, err := measureOverviewSizeWithPublication(context.Background(), root, newScanPublication(context.Background(), nil))
	if !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("overview err = %v; want DeadlineExceeded", err)
	}
	stored, state, err := loadStoredOverviewMeasurement(root)
	if err != nil || stored != goodSize || state != scanComplete {
		t.Fatalf("timeout overwrote good snapshot: size=%d state=%s err=%v", stored, state, err)
	}

	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	_, err = measureOverviewSizeWithPublication(ctx, root, newScanPublication(ctx, nil))
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("canceled overview err = %v; want Canceled", err)
	}
	stored, state, err = loadStoredOverviewMeasurement(root)
	if err != nil || stored != goodSize || state != scanComplete {
		t.Fatalf("canceled measurement overwrote good snapshot: size=%d state=%s err=%v", stored, state, err)
	}
}
