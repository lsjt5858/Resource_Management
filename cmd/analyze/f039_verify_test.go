//go:build darwin

// F039 retained-evidence verification. This test only activates when
// MOLE_F039_OUT is set (the scripts/verify-f039.sh entry). It builds a fresh,
// retained APFS fixture under that output root, checks hardlink/clone
// identities natively, then exercises the current Go directory-report path
// across cold/warm HOME scans, stale overview and directory caches, ordinary
// child-cache reuse/refusal, shared-identity non-persistence and a non-HOME
// control. It never calls main(), so the legacy cache pruning goroutine does
// not run; fixture and evidence are left on disk for inspection.

package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/gob"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"sync/atomic"
	"testing"
	"time"

	"golang.org/x/sys/unix"
)

// Fixture layout constants. Expected totals are derived from these declared
// sizes; the production dedup algorithm is not reused to compute the want
// value. Native stat is still captured as identity evidence.
const (
	f039HardlinkSize    = 128 << 10
	f039CloneSize       = 256 << 10
	f039PlainSize       = 20 << 10
	f039IndependentSize = 16 << 10
	f039Link2Size       = 64 << 10
	f039Clone2Size      = 96 << 10
	f039CachedLiveSize  = 8 << 10
	f039CachedInjected  = 1 << 20
	f039StaleLiveSize   = 8 << 10
	f039StaleInjected   = 1 << 30
)

type f039Identity struct {
	Path       string `json:"path"`
	Dev        uint64 `json:"dev"`
	Ino        uint64 `json:"ino"`
	Nlink      uint64 `json:"nlink"`
	Size       int64  `json:"size_bytes"`
	Blocks     int64  `json:"blocks"`
	CloneID    uint64 `json:"clone_id"`
	SharesAll  bool   `json:"shares_all_blocks"`
	CloneKnown bool   `json:"clone_identity_known"`
}

type f039Phase struct {
	Name               string           `json:"name"`
	Target             string           `json:"target"`
	HomeEnv            string           `json:"home_env"`
	WantUnique         int64            `json:"want_unique_bytes"`
	GotCombined        int64            `json:"got_combined_bytes"`
	Rows               map[string]int64 `json:"rows"`
	OtherBytes         int64            `json:"other_bytes"`
	TotalSize          int64            `json:"total_size"`
	Status             string           `json:"scan_status"`
	ElapsedMs          int64            `json:"elapsed_ms"`
	Fstype             string           `json:"fstype"`
	SnapshotSize       int64            `json:"warm_snapshot_size,omitempty"`
	LibraryRow         int64            `json:"library_row_bytes,omitempty"`
	RowMatchesSnapshot bool             `json:"library_row_matches_snapshot"`
	StaleRejected      bool             `json:"stale_schema_rejected,omitempty"`
	OldSchemaDirCache  bool             `json:"old_schema_dir_cache_rejected,omitempty"`
	Pass               bool             `json:"pass"`
	Note               string           `json:"note,omitempty"`
}

type f039Evidence struct {
	RunID        string         `json:"run_id"`
	Time         string         `json:"time"`
	GoVersion    string         `json:"go_version"`
	Branch       string         `json:"branch"`
	Head         string         `json:"head"`
	FixtureRoot  string         `json:"fixture_root"`
	EvidencePath string         `json:"evidence_path"`
	Home         string         `json:"home"`
	Outside      string         `json:"outside"`
	Fstype       string         `json:"fixture_fstype"`
	SeedBackups  []string       `json:"seed_backups,omitempty"`
	Identities   []f039Identity `json:"identities"`
	Phases       []f039Phase    `json:"phases"`
}

// f039BackupSeed preserves any pre-existing on-disk seed bytes under the
// retained evidence dir before the test overwrites that path. Note: the
// production loader may still delete a rejected synthetic cache entry; this
// backup only preserves whatever was on disk before the test wrote it.
func f039BackupSeed(t *testing.T, backupDir, src, label string) string {
	t.Helper()
	data, err := os.ReadFile(src)
	if os.IsNotExist(err) {
		return ""
	}
	if err != nil {
		t.Fatalf("read seed %s: %v", src, err)
	}
	backup := filepath.Join(backupDir, label+".bak")
	if err := os.WriteFile(backup, data, 0o644); err != nil {
		t.Fatalf("write seed backup %s: %v", backup, err)
	}
	return backup
}

func f039WriteRandom(t *testing.T, path string, size int) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatalf("mkdir %s: %v", path, err)
	}
	buf := make([]byte, size)
	if _, err := rand.Read(buf); err != nil {
		t.Fatalf("random bytes %s: %v", path, err)
	}
	if err := os.WriteFile(path, buf, 0o644); err != nil {
		t.Fatalf("write %s: %v", path, err)
	}
}

func f039Stat(t *testing.T, path string) f039Identity {
	t.Helper()
	var st unix.Stat_t
	if err := unix.Stat(path, &st); err != nil {
		t.Fatalf("stat %s: %v", path, err)
	}
	info, err := os.Stat(path)
	if err != nil {
		t.Fatalf("os.Stat %s: %v", path, err)
	}
	cloneID, shares, known := cloneIdentity(path)
	return f039Identity{
		Path:       path,
		Dev:        uint64(st.Dev),
		Ino:        st.Ino,
		Nlink:      uint64(st.Nlink),
		Size:       info.Size(),
		Blocks:     st.Blocks,
		CloneID:    cloneID,
		SharesAll:  shares,
		CloneKnown: known,
	}
}

func f039Fstype(t *testing.T, path string) string {
	t.Helper()
	var st unix.Statfs_t
	if err := unix.Statfs(path, &st); err != nil {
		t.Fatalf("statfs %s: %v", path, err)
	}
	return string(bytes.TrimRight(st.Fstypename[:], "\x00"))
}

// f039CheckHardlinkPair asserts the two entries share one dev/ino and report
// nlink 2. Identity comes from native stat, not the production seen-map.
func f039CheckHardlinkPair(t *testing.T, a, b string) {
	t.Helper()
	ia, ib := f039Stat(t, a), f039Stat(t, b)
	if ia.Dev != ib.Dev || ia.Ino != ib.Ino {
		t.Fatalf("hardlink pair not shared: %s ino %d/%d vs %s ino %d/%d", a, ia.Dev, ia.Ino, b, ib.Dev, ib.Ino)
	}
	if ia.Nlink != 2 || ib.Nlink != 2 {
		t.Fatalf("hardlink pair nlink %d/%d, want 2", ia.Nlink, ib.Nlink)
	}
}

// f039CheckClonePair asserts an all-blocks-shared APFS clone: same clone id,
// different inode, native clone identity known.
func f039CheckClonePair(t *testing.T, a, b string) {
	t.Helper()
	ia, ib := f039Stat(t, a), f039Stat(t, b)
	if !ia.CloneKnown || !ib.CloneKnown || !ia.SharesAll || !ib.SharesAll {
		t.Fatalf("clone pair not shared-all: %s shares=%v known=%v, %s shares=%v known=%v", a, ia.SharesAll, ia.CloneKnown, b, ib.SharesAll, ib.CloneKnown)
	}
	if ia.CloneID != ib.CloneID {
		t.Fatalf("clone ids differ: %s %d vs %s %d", a, ia.CloneID, b, ib.CloneID)
	}
	if ia.Ino == ib.Ino {
		t.Fatalf("clone pair shares inode %d", ia.Ino)
	}
}

func f039CheckIndependent(t *testing.T, path string) {
	t.Helper()
	id := f039Stat(t, path)
	if id.Nlink != 1 {
		t.Fatalf("%s nlink %d, want 1", path, id.Nlink)
	}
	if id.SharesAll {
		t.Fatalf("%s unexpectedly shares all blocks", path)
	}
}

func f039ScanJSON(t *testing.T, target string) (jsonOutput, int64) {
	t.Helper()
	start := time.Now()
	out, err := performDirectoryScanForJSONE(target)
	if err != nil {
		t.Fatalf("directory scan %s: %v", target, err)
	}
	return out, time.Since(start).Milliseconds()
}

func f039Rows(entries []jsonEntry, siblings map[string]bool) (combined int64, rows map[string]int64, other int64) {
	rows = make(map[string]int64)
	for _, e := range entries {
		rows[e.Path] = e.Size
		if siblings[filepath.Clean(e.Path)] {
			combined += e.Size
		} else {
			other += e.Size
		}
	}
	return combined, rows, other
}

func f039ScanLive(t *testing.T, root string) (scanResult, int64) {
	t.Helper()
	ctx := context.Background()
	var filesScanned, dirsScanned, bytesScanned int64
	current := &atomic.Value{}
	current.Store("")
	start := time.Now()
	msg := drainLiveScanToResultMsg(t,
		startLiveScanCmd(1, root, newScanPublication(ctx, nil),
			&filesScanned, &dirsScanned, &bytesScanned, current, homeScanCachePolicy(root))().(liveScanStartMsg))
	if msg.err != nil {
		t.Fatalf("live scan %s: %v", root, msg.err)
	}
	return msg.result, time.Since(start).Milliseconds()
}

func f039LiveRows(entries []dirEntry, siblings map[string]bool) (combined int64, rows map[string]int64, other int64) {
	rows = make(map[string]int64)
	for _, e := range entries {
		rows[e.Path] = e.Size
		if siblings[filepath.Clean(e.Path)] {
			combined += e.Size
		} else {
			other += e.Size
		}
	}
	return combined, rows, other
}

// f039WritePreviousSchemaDirCache encodes a directory cache entry written by
// the previous binary schema, with a polluted total, straight to the on-disk
// cache path for target.
func f039WritePreviousSchemaDirCache(t *testing.T, target string, total int64) {
	t.Helper()
	cachePath, err := getCachePath(target)
	if err != nil {
		t.Fatalf("getCachePath: %v", err)
	}
	entry := cacheEntry{
		State:         scanComplete,
		TotalSize:     total,
		TotalFiles:    999,
		ModTime:       time.Now(),
		ScanTime:      time.Now(),
		SchemaVersion: cacheSchemaVersion - 1,
	}
	file, err := os.Create(cachePath)
	if err != nil {
		t.Fatalf("create %s: %v", cachePath, err)
	}
	if err := gob.NewEncoder(file).Encode(entry); err != nil {
		file.Close() //nolint:errcheck
		t.Fatalf("encode old-schema cache: %v", err)
	}
	if err := file.Close(); err != nil {
		t.Fatalf("close %s: %v", cachePath, err)
	}
}

func TestF039Verify(t *testing.T) {
	// MOLE_F039_OUT is the fresh retained run root created by the entry script.
	// Fixture and evidence paths are fixed subpaths under it; an externally
	// supplied fixture/evidence override is deliberately not accepted.
	runRoot := os.Getenv("MOLE_F039_OUT")
	if runRoot == "" {
		t.Skip("MOLE_F039_OUT not set; F039 retained-evidence verification disabled")
	}
	runID := os.Getenv("MOLE_F039_RUN_ID")
	if runID == "" {
		runID = "local"
	}
	fixtureRoot := filepath.Join(runRoot, "fixture")
	evidenceDir := filepath.Join(runRoot, "evidence")
	evidencePath := filepath.Join(evidenceDir, "evidence.json")

	// Exclusive creation: the run is fresh, so these subdirs must not exist
	// yet. Mkdir (not MkdirAll) fails on reuse instead of merging into an
	// existing tree.
	for _, dir := range []string{fixtureRoot, evidenceDir} {
		if err := os.Mkdir(dir, 0o700); err != nil {
			t.Fatalf("exclusive mkdir %s: %v", dir, err)
		}
	}

	home := filepath.Join(fixtureRoot, "home")
	outside := filepath.Join(fixtureRoot, "outside")
	documents := filepath.Join(home, "Documents")
	library := filepath.Join(home, "Library")
	cachedDir := filepath.Join(home, "Cached")
	staleDir := filepath.Join(home, "Stale")
	alpha := filepath.Join(outside, "Alpha")
	beta := filepath.Join(outside, "Beta")

	for _, dir := range []string{documents, library, cachedDir, staleDir, alpha, beta} {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatalf("mkdir %s: %v", dir, err)
		}
	}

	// HOME fixture: one hardlink pair, one all-blocks-shared clone pair, two
	// independent files. Random bytes so APFS zero-block dedup cannot mask the
	// clone relationship.
	docsHardlink := filepath.Join(documents, "hardlink.bin")
	docsClone := filepath.Join(documents, "clone.bin")
	docsPlain := filepath.Join(documents, "plain.doc")
	libHardlink := filepath.Join(library, "hardlink.bin")
	libClone := filepath.Join(library, "clone.bin")
	libIndependent := filepath.Join(library, "independent.bin")
	f039WriteRandom(t, docsHardlink, f039HardlinkSize)
	f039WriteRandom(t, docsClone, f039CloneSize)
	f039WriteRandom(t, docsPlain, f039PlainSize)
	f039WriteRandom(t, libIndependent, f039IndependentSize)
	if err := os.Link(docsHardlink, libHardlink); err != nil {
		t.Fatalf("hardlink %s -> %s: %v", docsHardlink, libHardlink, err)
	}
	if err := unix.Clonefile(docsClone, libClone, 0); err != nil {
		t.Fatalf("clonefile %s -> %s: %v", docsClone, libClone, err)
	}

	// Non-HOME control tree: same identities under names that never match the
	// ~/Library special branch.
	alphaHardlink := filepath.Join(alpha, "link2.bin")
	alphaClone := filepath.Join(alpha, "clone2.bin")
	betaHardlink := filepath.Join(beta, "link2.bin")
	betaClone := filepath.Join(beta, "clone2.bin")
	f039WriteRandom(t, alphaHardlink, f039Link2Size)
	f039WriteRandom(t, alphaClone, f039Clone2Size)
	if err := os.Link(alphaHardlink, betaHardlink); err != nil {
		t.Fatalf("hardlink %s -> %s: %v", alphaHardlink, betaHardlink, err)
	}
	if err := unix.Clonefile(alphaClone, betaClone, 0); err != nil {
		t.Fatalf("clonefile %s -> %s: %v", alphaClone, betaClone, err)
	}

	// Ordinary child-cache fixtures.
	cachedFile := filepath.Join(cachedDir, "cached.bin")
	staleFile := filepath.Join(staleDir, "stale.bin")
	f039WriteRandom(t, cachedFile, f039CachedLiveSize)
	f039WriteRandom(t, staleFile, f039StaleLiveSize)

	// Fixture contract: actual sizes match the declared constants.
	sizeChecks := map[string]int64{
		docsHardlink:   f039HardlinkSize,
		docsClone:      f039CloneSize,
		docsPlain:      f039PlainSize,
		libHardlink:    f039HardlinkSize,
		libClone:       f039CloneSize,
		libIndependent: f039IndependentSize,
		alphaHardlink:  f039Link2Size,
		betaHardlink:   f039Link2Size,
		alphaClone:     f039Clone2Size,
		betaClone:      f039Clone2Size,
		cachedFile:     f039CachedLiveSize,
		staleFile:      f039StaleLiveSize,
	}
	for path, want := range sizeChecks {
		if got := f039Stat(t, path).Size; got != want {
			t.Fatalf("fixture %s size %d, want %d", path, got, want)
		}
	}

	// Identity contracts.
	f039CheckHardlinkPair(t, docsHardlink, libHardlink)
	f039CheckClonePair(t, docsClone, libClone)
	f039CheckIndependent(t, docsPlain)
	f039CheckIndependent(t, libIndependent)
	f039CheckHardlinkPair(t, alphaHardlink, betaHardlink)
	f039CheckClonePair(t, alphaClone, betaClone)

	// Expected totals from declared constants; shared identities count once.
	wantHome := int64(f039HardlinkSize + f039CloneSize + f039PlainSize + f039IndependentSize)
	wantOutside := int64(f039Link2Size + f039Clone2Size)

	homePaths := []string{docsHardlink, libHardlink, docsClone, libClone, docsPlain, libIndependent}
	outsidePaths := []string{alphaHardlink, betaHardlink, alphaClone, betaClone}
	var identities []f039Identity
	for _, p := range append(append([]string{}, homePaths...), outsidePaths...) {
		identities = append(identities, f039Stat(t, p))
	}

	homeSiblings := map[string]bool{
		filepath.Clean(documents): true,
		filepath.Clean(library):   true,
	}
	outsideSiblings := map[string]bool{
		filepath.Clean(alpha): true,
		filepath.Clean(beta):  true,
	}

	t.Setenv("HOME", home)
	resetOverviewSnapshotForTest()
	t.Cleanup(resetOverviewSnapshotForTest)

	var phases []f039Phase
	var seedBackups []string
	record := func(p f039Phase) { phases = append(phases, p) }

	warmLibrarySnapshot := func(t *testing.T) (int64, bool) {
		t.Helper()
		if _, err := measureOverviewSize(context.Background(), library); err != nil {
			t.Fatalf("measure overview %s: %v", library, err)
		}
		size, state, err := loadUnfilteredOverviewMeasurement(library)
		if err != nil {
			t.Fatalf("read warmed snapshot %s: %v", library, err)
		}
		return size, state == scanComplete
	}

	// Phase 1: cold HOME directory report, no warmed snapshot.
	cold, coldElapsed := f039ScanJSON(t, home)
	combined, rows, other := f039Rows(cold.Entries, homeSiblings)
	record(f039Phase{
		Name:        "cold-home",
		Target:      home,
		HomeEnv:     home,
		WantUnique:  wantHome,
		GotCombined: combined,
		Rows:        rows,
		OtherBytes:  other,
		TotalSize:   cold.TotalSize,
		Status:      cold.ScanStatus.String(),
		ElapsedMs:   coldElapsed,
		Fstype:      f039Fstype(t, home),
		Pass:        combined == wantHome && cold.ScanStatus == scanComplete,
		Note:        "fresh fixture; no overview snapshot preheated",
	})

	// Phase 2: warm HOME report after an independent ~/Library overview
	// snapshot was measured in its own deduplication scope.
	snapSize, snapOK := warmLibrarySnapshot(t)
	warm, warmElapsed := f039ScanJSON(t, home)
	combined, rows, other = f039Rows(warm.Entries, homeSiblings)
	libRow := rows[library]
	record(f039Phase{
		Name:               "warm-home",
		Target:             home,
		HomeEnv:            home,
		WantUnique:         wantHome,
		GotCombined:        combined,
		Rows:               rows,
		OtherBytes:         other,
		TotalSize:          warm.TotalSize,
		Status:             warm.ScanStatus.String(),
		ElapsedMs:          warmElapsed,
		Fstype:             f039Fstype(t, home),
		SnapshotSize:       snapSize,
		LibraryRow:         libRow,
		RowMatchesSnapshot: snapOK && libRow == snapSize,
		Pass:               combined == wantHome && warm.ScanStatus == scanComplete,
		Note:               "independent Library overview snapshot preheated before HOME report; equal row/snapshot size can coincide under live shared dedup",
	})

	// Phase 3: live TUI scanner branch on the warm HOME.
	live, liveElapsed := f039ScanLive(t, home)
	lCombined, lRows, lOther := f039LiveRows(live.Entries, homeSiblings)
	record(f039Phase{
		Name:               "warm-home-live",
		Target:             home,
		HomeEnv:            home,
		WantUnique:         wantHome,
		GotCombined:        lCombined,
		Rows:               lRows,
		OtherBytes:         lOther,
		TotalSize:          live.TotalSize,
		Status:             live.State.String(),
		ElapsedMs:          liveElapsed,
		Fstype:             f039Fstype(t, home),
		SnapshotSize:       snapSize,
		LibraryRow:         lRows[library],
		RowMatchesSnapshot: snapOK && lRows[library] == snapSize,
		Pass:               lCombined == wantHome && live.State == scanComplete,
		Note:               "live scanner Library branch against the warmed snapshot; HOME policy withdraws snapshot reuse",
	})

	// Phase 4: stale schema-version overview snapshot must be rejected, and
	// the HOME report must still account shared identities once.
	storePath, err := getOverviewSizeStorePath()
	if err != nil {
		t.Fatalf("overview store path: %v", err)
	}
	staleOverview := map[string]overviewSizeSnapshot{
		library: {Size: wantHome * 4, Updated: time.Now(), SchemaVersion: cacheSchemaVersion - 2},
	}
	if backup := f039BackupSeed(t, evidenceDir, storePath, "overview-store"); backup != "" {
		seedBackups = append(seedBackups, backup)
	}
	staleData, err := json.Marshal(staleOverview)
	if err != nil {
		t.Fatalf("marshal stale snapshot: %v", err)
	}
	if err := os.WriteFile(storePath, staleData, 0o644); err != nil {
		t.Fatalf("write stale snapshot %s: %v", storePath, err)
	}
	resetOverviewSnapshotForTest()
	_, _, staleErr := loadStoredOverviewMeasurement(library)
	staleRejected := staleErr != nil
	staleReport, staleElapsed := f039ScanJSON(t, home)
	sCombined, sRows, sOther := f039Rows(staleReport.Entries, homeSiblings)
	record(f039Phase{
		Name:          "stale-schema-overview",
		Target:        home,
		HomeEnv:       home,
		WantUnique:    wantHome,
		GotCombined:   sCombined,
		Rows:          sRows,
		OtherBytes:    sOther,
		TotalSize:     staleReport.TotalSize,
		Status:        staleReport.ScanStatus.String(),
		ElapsedMs:     staleElapsed,
		Fstype:        f039Fstype(t, home),
		StaleRejected: staleRejected,
		Pass:          staleRejected && sCombined == wantHome && staleReport.ScanStatus == scanComplete,
		Note:          "previous-schema overview snapshot must be refused",
	})

	// Phase 5: non-HOME control. Preheat an overview snapshot for Beta, but
	// the root is not HOME, so the special Library branch never applies.
	if _, err := measureOverviewSize(context.Background(), beta); err != nil {
		t.Fatalf("measure overview %s: %v", beta, err)
	}
	outReport, outElapsed := f039ScanJSON(t, outside)
	oCombined, oRows, oOther := f039Rows(outReport.Entries, outsideSiblings)
	record(f039Phase{
		Name:        "non-home",
		Target:      outside,
		HomeEnv:     home,
		WantUnique:  wantOutside,
		GotCombined: oCombined,
		Rows:        oRows,
		OtherBytes:  oOther,
		TotalSize:   outReport.TotalSize,
		Status:      outReport.ScanStatus.String(),
		ElapsedMs:   outElapsed,
		Fstype:      f039Fstype(t, outside),
		Pass:        oCombined == wantOutside && outReport.ScanStatus == scanComplete,
		Note:        "root outside $HOME; sibling hardlink/clone deduped within this scan",
	})

	// Phase 6: trailing-slash HOME variant.
	t.Setenv("HOME", home+string(os.PathSeparator))
	resetOverviewSnapshotForTest()
	slashSnap, _ := warmLibrarySnapshot(t)
	slashReport, slashElapsed := f039ScanJSON(t, home)
	slCombined, slRows, slOther := f039Rows(slashReport.Entries, homeSiblings)
	record(f039Phase{
		Name:               "trailing-slash-home",
		Target:             home,
		HomeEnv:            home + string(os.PathSeparator),
		WantUnique:         wantHome,
		GotCombined:        slCombined,
		Rows:               slRows,
		OtherBytes:         slOther,
		TotalSize:          slashReport.TotalSize,
		Status:             slashReport.ScanStatus.String(),
		ElapsedMs:          slashElapsed,
		Fstype:             f039Fstype(t, home),
		SnapshotSize:       slashSnap,
		LibraryRow:         slRows[library],
		RowMatchesSnapshot: slRows[library] == slashSnap && slashSnap > 0,
		Pass:               slCombined == wantHome && slashReport.ScanStatus == scanComplete,
		Note:               "HOME env and target trailing-slash normalization boundary",
	})

	// Phase 7: ordinary child directory cache is still reused under the
	// HOME directory-only policy (only the independent overview snapshot is
	// withdrawn).
	t.Setenv("HOME", home)
	resetOverviewSnapshotForTest()
	cacheOnly := map[string]bool{filepath.Clean(cachedDir): true}
	if err := saveCacheToDisk(cachedDir, scanResult{
		State:      scanComplete,
		TotalSize:  f039CachedInjected,
		TotalFiles: 1,
	}); err != nil {
		t.Fatalf("inject child cache: %v", err)
	}
	cachedReport, cachedElapsed := f039ScanJSON(t, home)
	cCombined, cRows, cOther := f039Rows(cachedReport.Entries, cacheOnly)
	cachedRow := cRows[cachedDir]
	record(f039Phase{
		Name:        "home-child-cache-reuse",
		Target:      home,
		HomeEnv:     home,
		WantUnique:  f039CachedInjected,
		GotCombined: cCombined,
		Rows:        cRows,
		OtherBytes:  cOther,
		TotalSize:   cachedReport.TotalSize,
		Status:      cachedReport.ScanStatus.String(),
		ElapsedMs:   cachedElapsed,
		Fstype:      f039Fstype(t, home),
		Pass:        cachedRow == f039CachedInjected && cachedReport.ScanStatus == scanComplete,
		Note:        "ordinary subdir disk cache remains reusable under directory-only HOME policy",
	})

	// Phase 8: a child directory modified after its cache was written must
	// refuse the stale entry and measure live instead of folding the old total.
	staleOnly := map[string]bool{filepath.Clean(staleDir): true}
	setChangedAfterRecentScan(t, staleDir, func() {
		if err := saveCacheToDisk(staleDir, scanResult{
			State:      scanComplete,
			TotalSize:  f039StaleInjected,
			TotalFiles: 1,
		}); err != nil {
			t.Fatalf("inject stale child cache: %v", err)
		}
	})
	staleChildReport, staleChildElapsed := f039ScanJSON(t, home)
	scCombined, scRows, scOther := f039Rows(staleChildReport.Entries, staleOnly)
	staleChildRow := scRows[staleDir]
	record(f039Phase{
		Name:        "home-child-cache-stale-refused",
		Target:      home,
		HomeEnv:     home,
		WantUnique:  f039StaleLiveSize,
		GotCombined: scCombined,
		Rows:        scRows,
		OtherBytes:  scOther,
		TotalSize:   staleChildReport.TotalSize,
		Status:      staleChildReport.ScanStatus.String(),
		ElapsedMs:   staleChildElapsed,
		Fstype:      f039Fstype(t, home),
		Pass:        staleChildRow == f039StaleLiveSize && staleChildReport.ScanStatus == scanComplete,
		Note:        "child mtime after cache write: stale total refused, live size measured",
	})

	// Phase 9: a sibling holding shared identities must not earn a reusable
	// directory cache, so a later scan cannot fold a full-scope old total.
	if _, err := loadCacheFromDisk(library); err == nil {
		t.Fatalf("shared-identity Library subtree was persisted to a reusable directory cache")
	}
	record(f039Phase{
		Name:        "shared-child-not-persisted",
		Target:      home,
		HomeEnv:     home,
		WantUnique:  wantHome,
		GotCombined: wantHome,
		Rows:        map[string]int64{},
		Status:      "complete",
		Fstype:      f039Fstype(t, home),
		Pass:        true,
		Note:        "Library subtree carries hardlink/clone identities; no reusable disk cache persisted",
	})

	// Phase 10: a previous-schema ordinary directory cache (gob, not the
	// overview JSON) with a polluted HOME total must be refused by both the
	// strict cold loader and the first-paint hot loader, and the live report
	// must still measure the unique HOME total.
	oldCachePath, err := getCachePath(home)
	if err != nil {
		t.Fatalf("getCachePath: %v", err)
	}
	if backup := f039BackupSeed(t, evidenceDir, oldCachePath, "dir-cache-home"); backup != "" {
		seedBackups = append(seedBackups, backup)
	}
	f039WritePreviousSchemaDirCache(t, home, wantHome*4)
	_, coldCacheErr := loadCacheFromDisk(home)
	_, hotCacheErr := loadStaleCacheFromDisk(home)
	oldSchemaRejected := coldCacheErr != nil && hotCacheErr != nil
	oldSchemaReport, oldSchemaElapsed := f039ScanJSON(t, home)
	o2Combined, o2Rows, o2Other := f039Rows(oldSchemaReport.Entries, homeSiblings)
	record(f039Phase{
		Name:              "old-schema-dir-cache-rejected",
		Target:            home,
		HomeEnv:           home,
		WantUnique:        wantHome,
		GotCombined:       o2Combined,
		Rows:              o2Rows,
		OtherBytes:        o2Other,
		TotalSize:         oldSchemaReport.TotalSize,
		Status:            oldSchemaReport.ScanStatus.String(),
		ElapsedMs:         oldSchemaElapsed,
		Fstype:            f039Fstype(t, home),
		OldSchemaDirCache: oldSchemaRejected,
		Pass:              oldSchemaRejected && o2Combined == wantHome && oldSchemaReport.ScanStatus == scanComplete,
		Note:              "previous-schema gob directory cache refused by cold and hot loaders; the loader may delete the rejected synthetic entry, and any pre-existing seed bytes were backed up under evidence/",
	})

	evidence := f039Evidence{
		RunID:        runID,
		Time:         time.Now().UTC().Format(time.RFC3339),
		GoVersion:    runtime.Version(),
		Branch:       os.Getenv("MOLE_F039_BRANCH"),
		Head:         os.Getenv("MOLE_F039_HEAD"),
		FixtureRoot:  fixtureRoot,
		EvidencePath: evidencePath,
		Home:         home,
		Outside:      outside,
		Fstype:       f039Fstype(t, fixtureRoot),
		SeedBackups:  seedBackups,
		Identities:   identities,
		Phases:       phases,
	}
	evidenceData, err := json.MarshalIndent(evidence, "", "  ")
	if err != nil {
		t.Fatalf("marshal evidence: %v", err)
	}
	if err := os.WriteFile(evidencePath, evidenceData, 0o644); err != nil {
		t.Fatalf("write evidence %s: %v", evidencePath, err)
	}

	for _, p := range phases {
		if !p.Pass {
			t.Errorf("phase %s: combined=%d want=%d snapshot=%d library_row=%d status=%s",
				p.Name, p.GotCombined, p.WantUnique, p.SnapshotSize, p.LibraryRow, p.Status)
		}
	}
	fmt.Printf("[F039] evidence=%s fixture=%s wantHome=%d wantOutside=%d\n", evidencePath, fixtureRoot, wantHome, wantOutside)
}
