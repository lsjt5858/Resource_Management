//go:build darwin

package main

import (
	"context"
	"crypto/rand"
	"errors"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"

	"golang.org/x/sys/unix"
)

// F094 contract (Mole 功能全览.html): file-by-file scans count APFS clones
// that share every block once; fast folder estimates can still count shared
// blocks more than once.
//
// Production sizing channels measured on one real APFS fixture:
//
//  1. per-file browse: scanPathConcurrent (native walker, seen dedup)
//  2. folded directory: measureFoldedDirWithLimiter (native walker, seen dedup)
//  3. overview logical fallback: getDirectoryLogicalSizeWithExclude (native
//     walker, seen dedup; only reached when the du probe fails)
//  4. overview du estimate: getDirectorySizeFromDuWithExcludeAndIgnores (the
//     production du probe; du has no clone identity and may charge shared
//     clones again)
//
// The three native channels must count the shared group once; the du channel
// is only required to stay >= the native total. This pins the stricter
// per-file side and does not change any estimate's counting semantics.
func TestPerFileScanDeduplicatesSharedClonesWhileDuEstimateMayCountAgain(t *testing.T) {
	root := t.TempDir()
	home := scanHome(t)
	t.Setenv("HOME", home)

	const oneMiB = 1 << 20
	writeRandom := func(path string) {
		t.Helper()
		data := make([]byte, oneMiB)
		if _, err := rand.Read(data); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, data, 0o644); err != nil {
			t.Fatal(err)
		}
	}

	base := filepath.Join(root, "base.bin")
	plain := filepath.Join(root, "plain.bin")
	writeRandom(base)
	writeRandom(plain)

	cloneA := filepath.Join(root, "clone-a.bin")
	cloneB := filepath.Join(root, "clone-b.bin")
	clonesSupported := true
	for _, dst := range []string{cloneA, cloneB} {
		if err := unix.Clonefile(base, dst, 0); err != nil {
			if errors.Is(err, unix.ENOTSUP) || errors.Is(err, unix.EXDEV) {
				t.Skipf("fixture filesystem cannot create an APFS clone: %v", err)
			}
			t.Fatalf("clonefile %s: %v", dst, err)
		}
	}
	hardlink := filepath.Join(root, "hardlink.bin")
	if err := os.Link(base, hardlink); err != nil {
		t.Fatal(err)
	}

	ctx := context.Background()
	var filesScanned, dirsScanned, bytesScanned int64
	current := &atomic.Value{}
	current.Store("")

	// Channel 1: per-file native browse.
	perFile, err := scanPathConcurrent(ctx, root, &filesScanned, &dirsScanned, &bytesScanned, current)
	if err != nil {
		t.Fatal(err)
	}
	if perFile.State != scanComplete {
		t.Fatalf("fixture scan state = %s", perFile.State)
	}
	if !perFile.hasSharedFiles {
		t.Fatal("shared clone/hardlink group was not flagged as shared")
	}

	// Channel 2: folded directory native walker.
	var foldedFiles, foldedDirs, foldedBytes int64
	folded, err := measureFoldedDirWithLimiter(ctx, root, newScanLimiter(0),
		&foldedFiles, &foldedDirs, &foldedBytes, current)
	if err != nil {
		t.Fatalf("folded walker: %v", err)
	}

	// Channel 3: overview logical fallback (native walk).
	logical, err := getDirectoryLogicalSizeWithExclude(ctx, root, "", nil)
	if err != nil {
		t.Fatalf("logical fallback: %v", err)
	}

	// Channel 4: overview du probe (production entry, real du subprocess).
	duBytes, err := getDirectorySizeFromDuWithExcludeAndIgnores(ctx, root, "", nil, overviewDuTimeout)
	if err != nil {
		t.Fatalf("du fast estimate failed: %v", err)
	}

	baseInfo, err := os.Lstat(base)
	if err != nil {
		t.Fatal(err)
	}
	plainInfo, err := os.Lstat(plain)
	if err != nil {
		t.Fatal(err)
	}
	wantNative := getActualFileSize(base, baseInfo) + getActualFileSize(plain, plainInfo)

	t.Logf("channel totals (bytes): per-file=%d folded-native=%d logical-fallback=%d du-estimate=%d (shared once target=%d, clonesSupported=%v)",
		perFile.TotalSize, folded.size, logical, duBytes, wantNative, clonesSupported)

	for name, native := range map[string]int64{
		"per-file":         perFile.TotalSize,
		"folded-native":    folded.size,
		"logical-fallback": logical,
	} {
		if native < wantNative-4096 || native > wantNative+4096 {
			t.Fatalf("%s native total %d, want around %d (shared group counted once)",
				name, native, wantNative)
		}
	}
	if duBytes < perFile.TotalSize {
		t.Fatalf("du estimate %d below native total %d", duBytes, perFile.TotalSize)
	}
}
