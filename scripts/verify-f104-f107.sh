#!/bin/bash
# F104 / F107 isolated-root verification.
#
# Formal CLI entry (router `./mole`):
#   F104  `mo purge --paths` (editor writes the shared config), then
#         `mo purge --dry-run [--include-empty]` against an isolated HOME.
#   F107  `mo installer --dry-run` against an isolated HOME fixture covering
#         every supported source location and suffix.
#
# Sourced deep probes cover clauses the headless formal entry cannot reach:
# producer-failure list discard, deletion-boundary identity/size recheck.
#
# All fixtures live under a fresh mktemp run directory; the real home and
# daily-use data are not touched. Purge and installer run under MOLE_DRY_RUN;
# no file is removed. No privilege install, no network, no commit/hook.
#
# Usage:
#   ./scripts/verify-f104-f107.sh [existing-output-parent]
#
# Exit 0 only when every F104/F107 assertion passes.

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/.." && pwd -P)"

OUT_PARENT="${1:-${MOLE_F104_F107_OUT:-/tmp}}"
if [[ ! -d "$OUT_PARENT" ]]; then
	echo "output parent does not exist: $OUT_PARENT" >&2
	exit 2
fi
OUT_PARENT="$(cd -P "$OUT_PARENT" && pwd -P)"

BRANCH="$(git -C "$PROJECT_ROOT" rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)"
HEAD_SHA="$(git -C "$PROJECT_ROOT" rev-parse HEAD 2>/dev/null || echo unknown)"
if [[ "$BRANCH" != "lxx" ]]; then
	echo "branch gate: expected lxx, got $BRANCH" >&2
	exit 2
fi

RUN_DIR="$(mktemp -d "$OUT_PARENT/f104-f107-run-XXXXXX")"
EV_DIR="$PROJECT_ROOT/review/f104-f107"
mkdir -p "$EV_DIR" "$RUN_DIR/tmp"

echo "[verify-f104-f107] project=$PROJECT_ROOT"
echo "[verify-f104-f107] branch=$BRANCH head=$HEAD_SHA"
echo "[verify-f104-f107] run dir=$RUN_DIR"

# ---------------------------------------------------------------------------
# Fixtures (all under $RUN_DIR; one fake HOME shared by the formal phases).
# ---------------------------------------------------------------------------
HOME_RUN="$RUN_DIR/home"
mkdir -p "$HOME_RUN/.config/mole" "$HOME_RUN/.cache/mole" "$RUN_DIR/tmp"

write_blob() { # path size
	local path="$1" size="$2"
	mkdir -p "$(dirname "$path")"
	printf '%*s' "$size" "" | tr ' ' 'x' > "$path"
}

# ---- F104 fixture ---------------------------------------------------------
# rootA is the configured scope; rootB is an unconfigured sibling.
# target at depth 2 (proj1), depth 6 (x/a/b/c/d/target) and depth 7
# (x/a/b/c/d/e/target); an empty 0B target for --include-empty.
mkdir -p "$HOME_RUN/rootA/proj1" "$HOME_RUN/rootA/x/a/b/c/d" "$HOME_RUN/rootA/x/a/b/c/d/e" \
	"$HOME_RUN/rootA/empty" "$HOME_RUN/rootB/proj2"
printf '[package]\nname="proj1"\nversion="0.1.0"\n' > "$HOME_RUN/rootA/proj1/Cargo.toml"
printf '[package]\nname="deep"\nversion="0.1.0"\n' > "$HOME_RUN/rootA/x/a/b/c/d/Cargo.toml"
printf '[package]\nname="deep7"\nversion="0.1.0"\n' > "$HOME_RUN/rootA/x/a/b/c/d/e/Cargo.toml"
printf '[package]\nname="proj2"\nversion="0.1.0"\n' > "$HOME_RUN/rootB/proj2/Cargo.toml"
mkdir -p "$HOME_RUN/rootA/proj1/target" "$HOME_RUN/rootA/x/a/b/c/d/target" \
	"$HOME_RUN/rootA/x/a/b/c/d/e/target" "$HOME_RUN/rootA/empty/target" \
	"$HOME_RUN/rootB/proj2/target"
# Non-empty artifacts for the default (non include-empty) list; empty/target
# stays 0B to exercise --include-empty.
write_blob "$HOME_RUN/rootA/proj1/target/junk.bin" 5000
write_blob "$HOME_RUN/rootA/x/a/b/c/d/target/junk.bin" 5000
touch -t 202001010101 \
	"$HOME_RUN/rootA/proj1" "$HOME_RUN/rootA/proj1/Cargo.toml" "$HOME_RUN/rootA/proj1/target" \
	"$HOME_RUN/rootA/x" "$HOME_RUN/rootA/x/a" "$HOME_RUN/rootA/x/a/b" "$HOME_RUN/rootA/x/a/b/c" \
	"$HOME_RUN/rootA/x/a/b/c/d" "$HOME_RUN/rootA/x/a/b/c/d/Cargo.toml" \
	"$HOME_RUN/rootA/x/a/b/c/d/target" "$HOME_RUN/rootA/x/a/b/c/d/e" \
	"$HOME_RUN/rootA/x/a/b/c/d/e/Cargo.toml" "$HOME_RUN/rootA/x/a/b/c/d/e/target" \
	"$HOME_RUN/rootA/empty" "$HOME_RUN/rootA/empty/target" \
	"$HOME_RUN/rootB/proj2" "$HOME_RUN/rootB/proj2/Cargo.toml" "$HOME_RUN/rootB/proj2/target" \
	"$HOME_RUN/rootA/proj1/target/junk.bin" "$HOME_RUN/rootA/x/a/b/c/d/target/junk.bin"

# Editor stub for the formal `mo purge --paths` entry: writes the scope line.
cat > "$RUN_DIR/editor.sh" <<'EOF'
#!/bin/bash
printf '~/rootA\n' > "$1"
EOF
chmod +x "$RUN_DIR/editor.sh"

# ---- F107 fixture ----------------------------------------------------------
mkdir -p "$HOME_RUN/Downloads" "$HOME_RUN/Desktop" \
	"$HOME_RUN/Library/Caches/Homebrew" \
	"$HOME_RUN/Library/Mobile Documents/com~apple~CloudDocs/Downloads" \
	"$HOME_RUN/Library/Containers/com.apple.mail/Data/Library/Mail Downloads" \
	"$HOME_RUN/Library/Application Support/Telegram Desktop"
write_blob "$HOME_RUN/Downloads/alpha.dmg" 11
write_blob "$HOME_RUN/Downloads/beta.pkg" 22
write_blob "$HOME_RUN/Downloads/gamma.mpkg" 33
write_blob "$HOME_RUN/Downloads/delta.iso" 44
write_blob "$HOME_RUN/Downloads/epsilon.xip" 55
write_blob "$HOME_RUN/Desktop/desk.pkg" 66
write_blob "$HOME_RUN/Desktop/sibling.pkg" 50
write_blob "$HOME_RUN/Library/Caches/Homebrew/brew.dmg" 77
write_blob "$HOME_RUN/Library/Mobile Documents/com~apple~CloudDocs/Downloads/icloud.dmg" 88
write_blob "$HOME_RUN/Library/Containers/com.apple.mail/Data/Library/Mail Downloads/mail.pkg" 99
write_blob "$HOME_RUN/Library/Application Support/Telegram Desktop/tg.dmg" 110

ZIP_WS="$RUN_DIR/zip-work"
mkdir -p "$ZIP_WS/Foo.app/Contents" "$ZIP_WS/plain"
printf 'app-plist' > "$ZIP_WS/Foo.app/Contents/Info.plist"
printf 'readme' > "$ZIP_WS/plain/readme.txt"
(cd "$ZIP_WS" && /usr/bin/zip -q -r "$HOME_RUN/Downloads/installer.zip" Foo.app)
(cd "$ZIP_WS/plain" && /usr/bin/zip -q "$HOME_RUN/Downloads/plain.zip" readme.txt)
printf 'not-a-zip-at-all-garbage' > "$HOME_RUN/Downloads/corrupt.zip"

# Descendant symlink inside a scanned root must not be followed.
mkdir -p "$RUN_DIR/outside"
write_blob "$RUN_DIR/outside/excluded.dmg" 131
ln -s "$RUN_DIR/outside/excluded.dmg" "$HOME_RUN/Downloads/linked-file.dmg"

# ---- Boundary / failure fixtures (sourced probes) ----------------------------
F107B_HOME="$RUN_DIR/f107b-home"
mkdir -p "$F107B_HOME/Downloads"
write_blob "$F107B_HOME/Downloads/good.dmg" 100
write_blob "$F107B_HOME/Downloads/mutate.dmg" 200
write_blob "$F107B_HOME/Downloads/vanish.dmg" 300

F107F_HOME="$RUN_DIR/f107f-home"
mkdir -p "$F107F_HOME/Downloads"
write_blob "$F107F_HOME/Downloads/ok.dmg" 12
BADROOT="$RUN_DIR/badroot"
mkdir -p "$BADROOT"
write_blob "$BADROOT/bad.dmg" 131
STUB_BIN="$RUN_DIR/stub-bin"
mkdir -p "$STUB_BIN"
cat > "$STUB_BIN/find" <<'STUB'
#!/bin/bash
hit=""
for a in "$@"; do
	if [[ "$a" == "$BADROOT" ]]; then hit="$a"; fi
done
if [[ -n "$hit" ]]; then
	echo "find: $hit: Input/output error" >&2
	exit 1
fi
exec /usr/bin/find "$@"
STUB
chmod +x "$STUB_BIN/find"

# ---------------------------------------------------------------------------
# Formal CLI runner (router binary, isolated env).
# ---------------------------------------------------------------------------
run_cli() { # label args...
	local label="$1"; shift
	env HOME="$HOME_RUN" TMPDIR="$RUN_DIR/tmp" MOLE_TEST_NO_AUTH=1 MO_NO_OPLOG=1 \
		XDG_CACHE_HOME="$HOME_RUN/.cache" PATH=/usr/bin:/bin \
		EDITOR="$RUN_DIR/editor.sh" \
		"$PROJECT_ROOT/mole" "$@" > "$RUN_DIR/$label.out" 2> "$RUN_DIR/$label.err" \
		|| echo "$?" > "$RUN_DIR/$label.rc"
	[[ -f "$RUN_DIR/$label.rc" ]] || echo 0 > "$RUN_DIR/$label.rc"
}

# F104: formal --paths entry writes the shared config, then two dry-run scans.
run_cli f104-paths purge --paths
run_cli f104-default purge --dry-run
run_cli f104-include purge --dry-run --include-empty

# F107: formal installer dry-run discovery.
run_cli f107-happy installer --dry-run

# ---------------------------------------------------------------------------
# Sourced deep probes: producer-failure discard and boundary recheck.
# ---------------------------------------------------------------------------
run_f107_boundary() {
	local dump="$1"
	env HOME="$F107B_HOME" TMPDIR="$RUN_DIR/tmp" MOLE_TEST_MODE=1 MOLE_TEST_NO_AUTH=1 \
		MO_NO_OPLOG=1 MO_USE_FIND=1 PATH=/usr/bin:/bin MOLE_DRY_RUN=1 \
		/bin/bash --noprofile --norc -c '
set -euo pipefail
source "'"$PROJECT_ROOT"'/bin/installer.sh"
scan_all_installers() { scan_installers_in_path "$HOME/Downloads" "$1" || return $?; }
rc=0
collect_installers || rc=$?
echo "META:collect_rc=$rc count=${#INSTALLER_PATHS[@]}"
indices=()
for ((i=0;i<${#INSTALLER_PATHS[@]};i++)); do indices+=("$i"); done
plan_rc=0
[[ ${#indices[@]} -gt 0 ]] && build_installer_delete_plan "${indices[@]}" || plan_rc=1
echo "META:plan_rc=$plan_rc plan_count=${#INSTALLER_DELETE_PATHS[@]}"
for ((i=0;i<${#INSTALLER_DELETE_PATHS[@]};i++)); do
	echo "PLAN:${INSTALLER_DELETE_SIZES[$i]}|${INSTALLER_DELETE_IDENTITIES[$i]}|${INSTALLER_DELETE_PATHS[$i]}"
done
for p in "${INSTALLER_PATHS[@]}"; do
	case "$p" in
		*mutate.dmg) printf "%400s" "" | tr " " "m" > "$p" ;;
		*vanish.dmg) rm -f "$p" ;;
	esac
done
exec_rc=0
execute_installer_delete_plan || exec_rc=$?
echo "META:execute_rc=$exec_rc"
for f in "${INSTALLER_DELETE_FAILURES[@]:-}"; do echo "FAIL:$f"; done
for p in good.dmg mutate.dmg; do
	[[ -e "$HOME/Downloads/$p" ]] && echo "PRESENT:$p" || echo "ABSENT:$p"
done
' > "$dump" 2> "$dump.stderr"
}

run_f107_failure() {
	local dump="$1"
	env HOME="$F107F_HOME" TMPDIR="$RUN_DIR/tmp" MOLE_TEST_MODE=1 MOLE_TEST_NO_AUTH=1 \
		MO_NO_OPLOG=1 MO_USE_FIND=1 PATH="$STUB_BIN:/usr/bin:/bin" BADROOT="$BADROOT" \
		/bin/bash --noprofile --norc -c '
set -euo pipefail
source "'"$PROJECT_ROOT"'/bin/installer.sh"
scan_all_installers() {
	scan_installers_in_path "$HOME/Downloads" "$1" || return $?
	scan_installers_in_path "$BADROOT" "$1" || return $?
}
rc=0
collect_installers || rc=$?
echo "META:collect_rc=$rc count=${#INSTALLER_PATHS[@]}"
if [[ ${#INSTALLER_PATHS[@]} -gt 0 ]]; then
	for p in "${INSTALLER_PATHS[@]}"; do echo "ROW:|discarded|$p"; done
fi
' > "$dump" 2> "$dump.stderr"
}

run_f107_boundary "$RUN_DIR/f107-boundary.dump"
run_f107_failure "$RUN_DIR/f107-failure.dump"

# ---------------------------------------------------------------------------
# Assertions.
# ---------------------------------------------------------------------------
python3 - "$RUN_DIR" "$EV_DIR" "$BRANCH" "$HEAD_SHA" <<'PY'
import os, re, sys, json

run, ev, branch, head = sys.argv[1:5]

def read(name):
    p = os.path.join(run, name)
    with open(p, encoding="utf-8") as fh:
        return fh.read().splitlines()

def rc_of(name):
    try:
        return open(os.path.join(run, name + ".rc")).read().strip()
    except OSError:
        return "0"

failures = []
def check(cond, msg):
    if not cond:
        failures.append(msg)

# ---- F104 formal CLI ----
home = os.path.join(run, "home")
paths_out = read("f104-paths.out")
with open(os.path.join(home, ".config/mole/purge_paths"), encoding="utf-8") as fh:
    config = fh.read()
check("~/rootA" in [l.strip() for l in config.splitlines() if l.strip() and not l.startswith("#")],
    f"F104 --paths did not persist the scope line: {config!r}")

def purge_rows(lines):
    rows = {}
    for ln in lines:
        ln = re.sub(r"\x1b\[[0-9;]*m", "", ln)
        m = re.search(r"\[DRY RUN\]\s+(.+?),\s+(\S+)", ln)
        if m:
            rows[m.group(1).strip()] = m.group(2)
    return rows

default_rows = purge_rows(read("f104-default.out"))
include_rows = purge_rows(read("f104-include.out"))

def endswith(rows, suf):
    return [p for p in rows if p.endswith(suf)]

check(len(endswith(default_rows, "proj1/target")) == 1,
      f"F104 formal scan missed the depth-2 target: {sorted(default_rows)}")
check(len(endswith(default_rows, "x/a/b/c/d/target")) == 1,
      f"F104 formal scan missed the depth-6 target: {sorted(default_rows)}")
check(len(endswith(default_rows, "x/a/b/c/d/e/target")) == 0,
      f"F104 depth-7 target leaked past the six-level limit")
check(len(endswith(default_rows, "rootB/proj2/target")) == 0,
      f"F104 unconfigured sibling leaked into the scan")
check(len(endswith(default_rows, "empty/target")) == 0,
      "F104 default mode leaked the zero-size candidate")
check(len(endswith(include_rows, "empty/target")) == 1,
      f"F104 --include-empty did not show the zero-size candidate: {sorted(include_rows)}")
check(len(endswith(include_rows, "rootB/proj2/target")) == 0,
      "F104 include mode leaked the unconfigured sibling")

# Dry-run preservation: every fixture target still on disk.
for rel in ["rootA/proj1/target", "rootA/x/a/b/c/d/target",
            "rootA/x/a/b/c/d/e/target", "rootA/empty/target", "rootB/proj2/target"]:
    check(os.path.isdir(os.path.join(home, rel)), f"F104 fixture removed: {rel}")

# ---- F107 formal CLI ----
happy = read("f107-happy.out")
check(rc_of("f107-happy") in ("0", "2"), f"F107 formal exit unexpected: {rc_of('f107-happy')}")
row_map = {}
for ln in happy:
    ln = re.sub(r"\x1b\[[0-9;]*m", "", ln)
    m = re.match(r"\s+(\S+)\s+(\S+)\s+\|\s+(\S+)", ln)
    if m:
        row_map[m.group(1)] = (int(m.group(2).rstrip("B")), m.group(3))

expected = {
    "alpha.dmg": (11, "Downloads"), "beta.pkg": (22, "Downloads"),
    "gamma.mpkg": (33, "Downloads"), "delta.iso": (44, "Downloads"),
    "epsilon.xip": (55, "Downloads"), "installer.zip": (None, "Downloads"),
    "desk.pkg": (66, "Desktop"), "sibling.pkg": (50, "Desktop"),
    "brew.dmg": (77, "Homebrew"), "icloud.dmg": (88, "iCloud"),
    "mail.pkg": (99, "Mail"), "tg.dmg": (110, "Telegram"),
}
check(len(row_map) == len(expected),
      f"F107 formal row count {len(row_map)} != expected {len(expected)}: {sorted(row_map)}")
for name, (size, source) in expected.items():
    check(name in row_map, f"F107 formal missing candidate: {name}")
    if name in row_map:
        got_size, got_source = row_map[name]
        if size is not None:
            check(got_size == size, f"F107 size mismatch {name}: {got_size} != {size}")
        check(got_source == source, f"F107 source mismatch {name}: {got_source} != {source}")

for skipped in ["plain.zip", "corrupt.zip", "excluded.dmg", "linked-file.dmg"]:
    check(skipped not in row_map, f"F107 skipped item leaked: {skipped}")

# ---- F107 boundary recheck (sourced probe) ----
boundary = read("f107-boundary.dump")
bmeta = [l for l in boundary if l.startswith("META:")]
check(any("collect_rc=0" in m for m in bmeta), f"F107 boundary collect failed: {bmeta}")
plan = [l[5:] for l in boundary if l.startswith("PLAN:")]
check(len(plan) == 3, f"F107 plan should hold 3 candidates, got {len(plan)}")
fails = [l[5:] for l in boundary if l.startswith("FAIL:")]
check(any("mutate.dmg" in f and "changed since scan" in f for f in fails),
      f"F107 boundary did not flag mutated file: {fails}")
check(any("vanish.dmg" in f and "missing" in f for f in fails),
      f"F107 boundary did not flag vanished file: {fails}")
check(not any("good.dmg" in f for f in fails), f"F107 good candidate wrongly failed: {fails}")
pres = [l[8:] for l in boundary if l.startswith("PRESENT:")]
check("good.dmg" in pres, "F107 good.dmg removed in dry-run")
check("mutate.dmg" in pres, "F107 mutate.dmg removed in dry-run")

# ---- F107 producer failure discards the list ----
failure = read("f107-failure.dump")
fmeta = [l for l in failure if l.startswith("META:")][0]
fcount = int(re.search(r"count=(\d+)", fmeta).group(1))
check("collect_rc=4" in fmeta, f"F107 failure should exit scan-failed (4), got {fmeta}")
check(fcount == 0, f"F107 failure left a partial list: {fcount}")
check(len([l for l in failure if l.startswith("ROW:")]) == 0,
      "F107 failure published a discarded prefix")

summary = {
    "branch": branch,
    "head": head,
    "f104_config": [l.strip() for l in config.splitlines() if l.strip() and not l.startswith("#")],
    "f104_default_rows": default_rows,
    "f104_include_rows": include_rows,
    "f107_formal_rows": {k: {"size": v[0], "source": v[1]} for k, v in row_map.items()},
    "f107_boundary_failures": fails,
    "f107_failure_meta": fmeta,
    "failures": failures,
}
with open(os.path.join(ev, "f104-f107-summary.json"), "w", encoding="utf-8") as fh:
    json.dump(summary, fh, indent=2, ensure_ascii=False)

if failures:
    print("[verify-f104-f107] FAIL:")
    for f in failures:
        print("  -", f)
    sys.exit(1)
print("[verify-f104-f107] PASS: F104 scope/depth/include-empty + F107 sources/suffixes/size/symlink/boundary/failure-discard")
PY

cp "$RUN_DIR/f104-paths.out" "$EV_DIR/f104-paths.out"
cp "$RUN_DIR/f104-default.out" "$EV_DIR/f104-default.out"
cp "$RUN_DIR/f104-include.out" "$EV_DIR/f104-include.out"
cp "$RUN_DIR/f107-happy.out" "$EV_DIR/f107-happy.out"
cp "$RUN_DIR/f107-boundary.dump" "$EV_DIR/f107-boundary.dump"
cp "$RUN_DIR/f107-failure.dump" "$EV_DIR/f107-failure.dump"

echo "[verify-f104-f107] evidence=$EV_DIR"
echo "[verify-f104-f107] scratch=$RUN_DIR"
