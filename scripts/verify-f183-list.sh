#!/bin/bash
# F183 retained-evidence verification entry (read-only against user data).
#
# Builds a fresh fixture inside a unique run directory under the caller-supplied
# output parent, then runs ONLY the read-only `uninstall --list` channel:
#   C · scratch HOME + injected per-user discovery roots
#   D · fresh fixture HOME, no override
# Both are checked against the exact expected three fixture paths (an empty
# list cannot pass by matching an empty expected set). A sandbox-exec profile
# denies reads on the host application roots/volumes; it does not loosen any
# existing permission.
#
# An independent F182 producer case records and checks two same-name apps
# at distinct paths and a symlink alias to an already-listed target.
#
# No existing file is deleted or overwritten: the run directory is a fresh
# mktemp name, fixture and cache are generated inside it, and evidence is kept
# on disk.
#
# Usage:
#   ./scripts/verify-f183-list.sh /existing/output/parent
#   MOLE_F183_OUT=/existing/output/parent ./scripts/verify-f183-list.sh
#
# Exit status is 0 only when both C and D match the exact expected paths.

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/.." && pwd -P)"

OUT_PARENT="${1:-${MOLE_F183_OUT:-}}"
if [[ -z "$OUT_PARENT" ]]; then
	echo "usage: $0 <existing-output-parent-dir>   (or set MOLE_F183_OUT)" >&2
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

BRANCH="$(git -C "$PROJECT_ROOT" rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)"
HEAD_SHA="$(git -C "$PROJECT_ROOT" rev-parse HEAD 2>/dev/null || echo unknown)"
if [[ "$BRANCH" != "lxx" ]]; then
	echo "branch gate: expected lxx, got $BRANCH" >&2
	exit 2
fi

# Fresh unique run directory; mktemp refuses to reuse an existing name.
RUN_DIR="$(mktemp -d "$OUT_PARENT/run-f183-XXXXXX")"
FIX="$RUN_DIR/fixture"
F182_FIX="$RUN_DIR/f182-fixture"
SCRATCH_HOME="$RUN_DIR/scratch-home"
PROFILE="$RUN_DIR/f183_sandbox.profile"
mkdir -p "$FIX/Applications" "$FIX/Library/Input Methods" \
	"$FIX/Library/Containers/io.playcover.PlayCover/Applications" \
	"$FIX/Applications/PlayCover" \
	"$F182_FIX/Applications/Extra" \
	"$SCRATCH_HOME"

echo "[verify-f183] project=$PROJECT_ROOT"
echo "[verify-f183] branch=$BRANCH head=$HEAD_SHA"
echo "[verify-f183] run dir=$RUN_DIR"
export MOLE_F183_BRANCH="$BRANCH" MOLE_F183_HEAD="$HEAD_SHA"

write_plist() {
	local plist="$1" bid="$2" name="${3:-}"
	mkdir -p "$(dirname "$plist")"
	{
		echo '<?xml version="1.0" encoding="UTF-8"?>'
		echo '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
		echo '<plist version="1.0"><dict>'
		echo "<key>CFBundleIdentifier</key><string>$bid</string>"
		if [[ -n "$name" ]]; then
			echo "<key>CFBundleDisplayName</key><string>$name</string>"
		fi
		echo '</dict></plist>'
	} > "$plist"
}

# F183 fixture: native app, input method, PlayCover flat bundle + launcher alias.
write_plist "$FIX/Applications/F183Fixture.app/Contents/Info.plist" com.f183.fixture F183Fixture
write_plist "$FIX/Library/Input Methods/F183IM.app/Contents/Info.plist" com.f183.im F183IM
PC_ROOT="$FIX/Library/Containers/io.playcover.PlayCover/Applications"
PC_BUNDLE="$PC_ROOT/com.f183.game.app"
write_plist "$PC_BUNDLE/Info.plist" com.f183.game F183Game
: > "$PC_BUNDLE/F183Game"
PC_ALIAS="$FIX/Applications/PlayCover/F183Game.app"
mkdir -p "$PC_ALIAS"
cp "$PC_BUNDLE/Info.plist" "$PC_ALIAS/Info.plist"
ln -s "$PC_BUNDLE/F183Game" "$PC_ALIAS/F183Game"

# F182 producer-input fixture: same app name, two bundle IDs and paths;
# a symlink alias pointing at an already-listed target.
write_plist "$F182_FIX/Applications/Alpha.app/Contents/Info.plist" com.f182.alpha "Shared Name"
write_plist "$F182_FIX/Applications/Extra/Alpha.app/Contents/Info.plist" com.f182.alpha2 "Shared Name"
ln -s "$F182_FIX/Applications/Alpha.app" "$F182_FIX/Applications/AlphaAlias.app"

# Host data read restriction only. `allow default` preserves the existing
# sandbox permissions; the three denies close the host app/volume roots so the
# list cannot enumerate or sample host bundles. No permission is widened.
cat > "$PROFILE" <<'PROFILE'
(version 1)
(allow default)
(deny file-read* (subpath "/Applications"))
(deny file-read* (subpath "/Library/Input Methods"))
(deny file-read* (subpath "/Volumes"))
PROFILE

run_list() {
	local label="$1" home="$2"
	shift 2
	local json="$RUN_DIR/$label.json" stderr="$RUN_DIR/$label.stderr" tmp="$RUN_DIR/tmp-$label"
	mkdir "$tmp"
	env -i LC_ALL=C TERM=dumb PATH=/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin \
		MO_NO_OPLOG=1 MOLE_TEST_NO_AUTH=1 HOMEBREW_NO_AUTO_UPDATE=1 \
		HOME="$home" TMPDIR="$tmp/" "$@" \
		/usr/bin/sandbox-exec -f "$PROFILE" "$PROJECT_ROOT/mole" uninstall --list \
		> "$json" 2> "$stderr"
	echo "[verify-f183] $label rc=$? rows=$(python3 -c 'import json,sys;print(len(json.load(open(sys.argv[1]))))' "$json")"
}

# C · synthetic scratch HOME, injected read-only discovery roots.
run_list postfix_list_injected "$SCRATCH_HOME" \
	env MOLE_UNINSTALL_USER_APPS_DIR="$FIX/Applications" \
	MOLE_UNINSTALL_USER_INPUT_METHODS_DIR="$FIX/Library/Input Methods" \
	MOLE_UNINSTALL_PLAYCOVER_APPS_DIR="$PC_ROOT"

# D · fresh fixture HOME, no override. Cache/metadata written here stays in the
# run-directory fixture copy.
run_list postfix_list_fixture_home "$FIX"

# F182 observational producer-input capture (fixture-native HOME, no override).
run_list f182_producer "$F182_FIX"

# Exact F183 assertions: both C and D must match the same three expected paths.
# An empty or alias-leaking list fails; 0=0 is not accepted.
python3 - "$RUN_DIR" "$FIX" <<'PY'
import json, os, sys
run, fix = sys.argv[1], sys.argv[2]
expected = {
    fix + "/Applications/F183Fixture.app",
    fix + "/Library/Input Methods/F183IM.app",
    fix + "/Library/Containers/io.playcover.PlayCover/Applications/com.f183.game.app",
}
alias = fix + "/Applications/PlayCover/F183Game.app"
assert len(expected) == 3, "expected set must be non-empty"

def load(label):
    with open(os.path.join(run, label + ".json")) as fh:
        return json.load(fh)

results = {}
for label in ("postfix_list_injected", "postfix_list_fixture_home"):
    rows = load(label)
    got = {r["path"] for r in rows}
    results[label] = {"paths": sorted(got), "rows": rows}
    assert len(rows) == 3, f"{label}: expected 3 rows, got {len(rows)}"
    assert got == expected, f"{label}: missing={sorted(expected - got)} extra={sorted(got - expected)}"
    assert alias not in got, f"{label}: PlayCover alias leaked into list"

assert results["postfix_list_injected"]["paths"] == results["postfix_list_fixture_home"]["paths"]

f182_rows = load("f182_producer")
f182_home = os.path.join(run, "f182-fixture", "Applications")
expected_apps = {
    ("Alpha", "com.f182.alpha", os.path.join(f182_home, "Alpha.app")),
    ("Alpha", "com.f182.alpha2", os.path.join(f182_home, "Extra", "Alpha.app")),
}
assert len(f182_rows) == 2
assert {(row["name"], row["bundle_id"], row["path"]) for row in f182_rows} == expected_apps
f182_obs = {
    "note": "Both same-name installs were listed; the symlink to the listed target was not a separate row.",
    "rows": f182_rows,
}
with open(os.path.join(run, "f182_producer_observation.json"), "w") as fh:
    json.dump(f182_obs, fh, indent=2)

summary = {
    "branch": os.environ.get("MOLE_F183_BRANCH", ""),
    "head": os.environ.get("MOLE_F183_HEAD", ""),
    "expected_paths": sorted(expected),
    "C_injected_paths": results["postfix_list_injected"]["paths"],
    "D_fixture_paths": results["postfix_list_fixture_home"]["paths"],
    "sets_equal": True,
    "alias_absent": True,
}
with open(os.path.join(run, "f183_list_set_match.json"), "w") as fh:
    json.dump(summary, fh, indent=2)
print("[verify-f183] C and D both match the exact expected 3 paths; alias skipped")
PY

echo "[verify-f183] evidence dir=$RUN_DIR"
echo "[verify-f183] C=$RUN_DIR/postfix_list_injected.json"
echo "[verify-f183] D=$RUN_DIR/postfix_list_fixture_home.json"
echo "[verify-f183] F182 observation=$RUN_DIR/f182_producer_observation.json"
