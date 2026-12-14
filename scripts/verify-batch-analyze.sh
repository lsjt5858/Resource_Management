#!/bin/bash
# Read-only batch verification for F093 / F094, with F095 interaction-contract
# coverage as the non-foreground fallback. Builds an isolated analyze-go from
# the current source tree, lays down a throwaway router shim, and runs the
# Python production checks plus targeted Go unit suites.
#
# Usage:
#   scripts/verify-batch-analyze.sh [evidence-dir]
#
# Isolation:
#   - binary, fixtures, fake HOME and TMPDIR live in a fresh mktemp directory
#   - no install, no privilege escalation, no foreground app, no Trash/clean
#   - no remote contact, no hook execution; the daily-use bin/analyze-go is
#     never overwritten
#
# Evidence is copied to review/f093-f094 by default; pass another existing
# directory to retain it elsewhere.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
EVIDENCE="${1:-$ROOT/review/f093-f094}"
WORK="$(mktemp -d /tmp/verify-batch-analyze.XXXXXX)"
trap 'chmod -R u+w "$WORK" 2>/dev/null || true' EXIT

mkdir -p "$WORK/bin" "$WORK/home" "$WORK/tmp" "$EVIDENCE"

# --- Go toolchain: pinned 1.26.10, matching docs/基线与复验.md -------------
if [[ -z "${GO:-}" ]]; then
  PINNED="/Users/bytedance/go/pkg/mod/golang.org/toolchain@v0.0.1-go1.26.10.darwin-arm64/bin/go"
  if [[ -x "$PINNED" ]]; then
    GO="$PINNED"
  else
    GO="$(command -v go)"
  fi
fi
GOROOT_GO="$(dirname "$(dirname "$GO")")"

export GOTOOLCHAIN=local GOPROXY=off CGO_ENABLED=0 GOMAXPROCS=2 \
  GODEBUG=asyncpreemptoff=1 MOLE_TEST_NO_AUTH=1 MO_NO_OPLOG=1 \
  TERM=dumb LC_ALL=C PATH=/usr/bin:/bin:/usr/sbin:/sbin

echo "[1/4] building isolated analyze-go -> $WORK/bin/analyze-go"
GOROOT="$GOROOT_GO" "$GO" build -ldflags "-s -w" -o "$WORK/bin/analyze-go" ./cmd/analyze

# Throwaway router shim: mole entrypoint, lib symlink, analyze.sh delegate.
cp "$ROOT/mole" "$WORK/mole"
chmod +x "$WORK/mole"
ln -sfn "$ROOT/lib" "$WORK/lib"
ln -sfn "$ROOT/bin/analyze.sh" "$WORK/bin/analyze.sh"

echo "[2/6] F093 production checks (overview / JSONL / Volumes / alias)"
python3 -B "$ROOT/scripts/verify-batch-analyze-f093.py" "$WORK" "$ROOT" \
  | tee "$EVIDENCE/f093-result.json"

echo "[3/6] F094 production checks (full / partial / unavailable)"
python3 -B "$ROOT/scripts/verify-batch-analyze-f094.py" "$WORK" "$ROOT" \
  | tee "$EVIDENCE/f094-result.json"

echo "[4/6] F094 APFS fixture through the production binary (clone/hardlink dedup, cache)"
python3 -B "$ROOT/scripts/verify-batch-analyze-f094-apfs.py" "$WORK" "$ROOT" \
  | tee "$EVIDENCE/f094-apfs-result.json"

echo "[5/6] F095 hidden-PTY production e2e (navigation / paging / T / filter / refresh; S live-sort)"
python3 -B "$ROOT/scripts/verify-batch-analyze-f095.py" "$WORK" "$ROOT" \
  | tee "$EVIDENCE/f095-result.json"

echo "[6/6] targeted Go unit suites (F094 states/shared blocks, F095 interaction)"
GOROOT="$GOROOT_GO" "$GO" test -p 1 -count=1 -v \
  -run 'TestClone|TestCountableFileSize|TestScanUnreadableDescendant|TestFoldedDirectoryRetainsPartial|TestDuFailureKeepsDiagnostic|TestOverviewMeasurementStoresDenial|TestHomeOverviewPreservesPartial|TestScanPathConcurrentCountsSharedBlockClonesOnce|TestDirectoryJSONDeduplicatesHardlinksAcrossRepeatedScans|TestScanPathConcurrentDedupsHardlinks' \
  ./cmd/analyze > "$EVIDENCE/f094-unit-tests.log" 2>&1

GOROOT="$GOROOT_GO" "$GO" test -p 1 -count=1 -v \
  -run 'TestUpdateKeyPagesThroughAnalyzeLists|TestLiveScanSortDefaultsToFreezeOnMove|TestLiveUpdatesSortOnceAtTick|TestLiveUpdateTickKeepsFilteredSelection|TestLeavingLargeFilesClearsLargeMultiSelected|TestEntryFilter|TestLargeFilter|TestPerformScanForJSONIncludesAllEntriesAndLargeFiles|TestEntryFilterDrillInPreservesFullParentOnBack' \
  ./cmd/analyze > "$EVIDENCE/f095-unit-tests.log" 2>&1

cp "$WORK/f093-result.json" "$EVIDENCE/f093-result.json"
cp "$WORK/f094-result.json" "$EVIDENCE/f094-result.json"
cp "$WORK/f094-apfs-result.json" "$EVIDENCE/f094-apfs-result.json"
cp "$WORK/f095-result.json" "$EVIDENCE/f095-result.json"

echo "evidence: $EVIDENCE"
echo "scratch:  $WORK (retained; remove manually if not needed)"
