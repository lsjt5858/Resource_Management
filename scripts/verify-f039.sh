#!/bin/bash
# F039 retained-evidence verification entry (read-only against user data).
#
# Builds a fresh retained APFS fixture, compiles the analyze test binary once
# offline, then runs it directly. No cleanup path is invoked: the run dir,
# fixture, work directory and evidence are kept on disk. The caller supplies
# an existing output parent outside the repository; a fresh run directory is
# created with mktemp and is never reused.
#
# Usage:
#   ./scripts/verify-f039.sh /existing/output/parent
#   MOLE_F039_OUT=/existing/output/parent ./scripts/verify-f039.sh
#
# Exit status is the test binary status. Evidence paths are printed at the end.

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/.." && pwd -P)"

OUT_PARENT="${1:-${MOLE_F039_OUT:-}}"
if [[ -z "$OUT_PARENT" ]]; then
	echo "usage: $0 <existing-output-parent-dir>   (or set MOLE_F039_OUT)" >&2
	exit 2
fi
if [[ ! -d "$OUT_PARENT" ]]; then
	echo "output parent does not exist: $OUT_PARENT" >&2
	exit 2
fi
OUT_PARENT="$(cd -P "$OUT_PARENT" && pwd -P)"
case "$OUT_PARENT" in
	"$PROJECT_ROOT"|"$PROJECT_ROOT"/*)
		echo "output parent must be outside the repository: $OUT_PARENT" >&2
		exit 2
		;;
esac

# Branch gate: this entry only validates the pinned lxx worktree.
BRANCH="$(git -C "$PROJECT_ROOT" rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)"
HEAD_SHA="$(git -C "$PROJECT_ROOT" rev-parse HEAD 2>/dev/null || echo unknown)"
if [[ "$BRANCH" != "lxx" ]]; then
	echo "branch gate: expected lxx, got $BRANCH" >&2
	exit 2
fi

# Fresh unique run directory; mktemp refuses to reuse an existing name.
RUN_DIR="$(mktemp -d "$OUT_PARENT/run-XXXXXX")"
LOG_DIR="$RUN_DIR/logs"
TMP_DIR="$RUN_DIR/tmp"
# Fixture and evidence subdirs are created exclusively by the test binary;
# only the log dir (TestMain retained branch) and tmp dir (GOTMPDIR) are
# provisioned here.
mkdir -p "$LOG_DIR" "$TMP_DIR"

echo "[verify-f039] project=$PROJECT_ROOT"
echo "[verify-f039] branch=$BRANCH head=$HEAD_SHA"
echo "[verify-f039] run dir=$RUN_DIR"

cd "$PROJECT_ROOT"

# Offline fixed toolchain. GOTMPDIR is isolated inside the retained run dir;
# the build -work directory is kept there too. GOCACHE is intentionally left
# at the shared existing go-build cache: a fresh/isolated GOCACHE crashes this
# local toolchain with "bad g in signal handler" on first populate, so it was
# verified unavailable and not forced. No module download, no network, no
# `go clean`, no legacy sweep.
export GOPROXY=off
export GOFLAGS=-mod=readonly
export GOTMPDIR="$TMP_DIR"
export MOLE_F039_OUT="$RUN_DIR"
export MOLE_F039_RUN_ID="$(basename "$RUN_DIR")"
export MOLE_F039_RETAINED_LOGS="$LOG_DIR"
export MOLE_F039_BRANCH="$BRANCH"
export MOLE_F039_HEAD="$HEAD_SHA"

TEST_BIN="$RUN_DIR/analyze.test"

echo "[verify-f039] compiling retained test binary (go test -c -work)..."
go test -c -work -mod=readonly -o "$TEST_BIN" ./cmd/analyze 2>&1 | tee "$RUN_DIR/build.log"

echo "[verify-f039] running retained test binary..."
set +e
"$TEST_BIN" -test.v -test.run '^TestF039Verify$' 2>&1 | tee "$RUN_DIR/run.log"
TEST_STATUS=${PIPESTATUS[0]}
set -e

echo "[verify-f039] test exit status=$TEST_STATUS"
echo "[verify-f039] run log: $RUN_DIR/run.log"
echo "[verify-f039] evidence: $RUN_DIR/evidence/evidence.json"

exit "$TEST_STATUS"
