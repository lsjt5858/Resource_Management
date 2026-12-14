#!/bin/bash
# F107 installer source-label audit (isolated, dry-run only).
#
# Scope: formal `mo installer --dry-run` display source mapping, bad-archive
# skip, external/symlinked descendant skip, deletion-boundary recheck, and
# producer-failure list discard.
#
# Gate: the Telegram relabel for "$HOME/Downloads/Telegram Desktop" is a
# user-visible source change. Without written maintainer approval for that
# exact change, this script does NOT edit bin/installer.sh. It records the
# current label as a gap, verifies every non-gated behavior still holds, and
# keeps a recommended patch in the evidence directory (text only).
#
# No source-filter flag exists or is claimed: help lists only --dry-run,
# --debug, -h. Acceptance is the displayed source per contract `b`.
#
# Usage:
#   ./scripts/verify-f107-source-label.sh [existing-output-parent]
#
# Exit 0 when every non-gated assertion passes; gaps are reported separately.

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/.." && pwd -P)"

OUT_PARENT="${1:-${MOLE_F107_SOURCE_OUT:-/tmp}}"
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

RUN_DIR="$(mktemp -d "$OUT_PARENT/f107-source-run-XXXXXX")"
EV_DIR="$PROJECT_ROOT/review/f107-source-label"
mkdir -p "$EV_DIR" "$RUN_DIR/tmp"

echo "[verify-f107-source-label] project=$PROJECT_ROOT"
echo "[verify-f107-source-label] branch=$BRANCH head=$HEAD_SHA"
echo "[verify-f107-source-label] run dir=$RUN_DIR"

write_blob() { # path size
	local path="$1" size="$2"
	mkdir -p "$(dirname "$path")"
	printf '%*s' "$size" "" | tr ' ' 'x' > "$path"
}

HOME_RUN="$RUN_DIR/home"
mkdir -p "$HOME_RUN/.config/mole" "$HOME_RUN/.cache"

# Supported-root fixtures.
mkdir -p "$HOME_RUN/Downloads" "$HOME_RUN/Desktop" \
	"$HOME_RUN/Library/Caches/Homebrew" \
	"$HOME_RUN/Library/Mobile Documents/com~apple~CloudDocs/Downloads" \
	"$HOME_RUN/Library/Containers/com.apple.mail/Data/Library/Mail Downloads" \
	"$HOME_RUN/Library/Application Support/Telegram Desktop" \
	"$HOME_RUN/Downloads/Telegram Desktop" \
	"$HOME_RUN/Downloads/Telegram Desktop Backup"

write_blob "$HOME_RUN/Downloads/alpha.dmg" 11
write_blob "$HOME_RUN/Desktop/desk.pkg" 66
write_blob "$HOME_RUN/Library/Caches/Homebrew/brew.dmg" 77
write_blob "$HOME_RUN/Library/Mobile Documents/com~apple~CloudDocs/Downloads/icloud.dmg" 88
write_blob "$HOME_RUN/Library/Containers/com.apple.mail/Data/Library/Mail Downloads/mail.pkg" 99
write_blob "$HOME_RUN/Library/Application Support/Telegram Desktop/tg-appsupport.dmg" 110
write_blob "$HOME_RUN/Downloads/Telegram Desktop/tg-in-dl.dmg" 120
write_blob "$HOME_RUN/Downloads/Telegram Desktop Backup/backup.dmg" 130

# Accepted installer ZIP (app entry); plain and corrupt archives are skipped.
ZIP_WS="$RUN_DIR/zip-work"
mkdir -p "$ZIP_WS/Foo.app/Contents" "$ZIP_WS/plain"
printf 'app-plist' > "$ZIP_WS/Foo.app/Contents/Info.plist"
printf 'readme' > "$ZIP_WS/plain/readme.txt"
(cd "$ZIP_WS" && /usr/bin/zip -q -r "$HOME_RUN/Downloads/installer.zip" Foo.app)
(cd "$ZIP_WS/plain" && /usr/bin/zip -q "$HOME_RUN/Downloads/plain.zip" readme.txt)
printf 'not-a-zip-at-all-garbage' > "$HOME_RUN/Downloads/corrupt.zip"

# Descendant symlink to an external file must not be followed.
mkdir -p "$RUN_DIR/outside"
write_blob "$RUN_DIR/outside/excluded.dmg" 140
ln -s "$RUN_DIR/outside/excluded.dmg" "$HOME_RUN/Downloads/linked-file.dmg"

# ---- Boundary / failure fixtures (sourced probes) ---------------------------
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

# Formal CLI runner (router binary, isolated env).
run_cli() { # label args...
	local label="$1"; shift
	env HOME="$HOME_RUN" TMPDIR="$RUN_DIR/tmp" MOLE_TEST_NO_AUTH=1 MO_NO_OPLOG=1 \
		XDG_CACHE_HOME="$HOME_RUN/.cache" PATH=/usr/bin:/bin MO_USE_FIND=1 \
		"$PROJECT_ROOT/mole" "$@" > "$RUN_DIR/$label.out" 2> "$RUN_DIR/$label.err" \
		|| echo "$?" > "$RUN_DIR/$label.rc"
	[[ -f "$RUN_DIR/$label.rc" ]] || echo 0 > "$RUN_DIR/$label.rc"
}

run_cli happy installer --dry-run

# ---- Sourced deep probes: boundary recheck and producer-failure discard ----
run_boundary() {
	local dump="$1"
	env HOME="$F107B_HOME" TMPDIR="$RUN_DIR/tmp" MOLE_TEST_MODE=1 MOLE_TEST_NO_AUTH=1 \
		MO_NO_OPLOG=1 MO_USE_FIND=1 PATH=/usr/bin:/bin MOLE_DRY_RUN=1 \
		/bin/bash --noprofile --norc -c '
set -euo pipefail
source "'"$PROJECT_ROOT"'/bin/installer.sh"
scan_all_installers() {
	scan_installers_in_path "$HOME/Downloads" "$1" || return $?
}
rc=0
collect_installers || rc=$?
echo "META:collect_rc=$rc count=${#INSTALLER_PATHS[@]}"
indices=()
for ((i=0;i<${#INSTALLER_PATHS[@]};i++)); do indices+=("$i"); done
plan_rc=0
[[ ${#indices[@]} -gt 0 ]] && build_installer_delete_plan "${indices[@]}" || plan_rc=1
echo "META:plan_rc=$plan_rc plan_count=${#INSTALLER_DELETE_PATHS[@]}"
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

run_failure() {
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

run_boundary "$RUN_DIR/f107-boundary.dump"
run_failure "$RUN_DIR/f107-failure.dump"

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

def text(name):
	p = os.path.join(run, name)
	try:
		with open(p, encoding="utf-8") as fh:
			return fh.read()
	except OSError:
		return ""

def rc_of(name):
	try:
		return open(os.path.join(run, name + ".rc")).read().strip()
	except OSError:
		return "0"

failures = []
gaps = []
def check(cond, msg):
	if not cond:
		failures.append(msg)

row_map = {}
for ln in read("happy.out"):
	ln = re.sub(r"\x1b\[[0-9;]*m", "", ln)
	m = re.match(r"\s+(\S+)\s+(\S+)\s+\|\s+(\S+)", ln)
	if m:
		row_map[m.group(1)] = {"size": m.group(2), "source": m.group(3)}

# Controls: expected current label matches contract `b` display source.
controls = {
	"alpha.dmg": (11, "Downloads"),
	"desk.pkg": (66, "Desktop"),
	"brew.dmg": (77, "Homebrew"),
	"icloud.dmg": (88, "iCloud"),
	"mail.pkg": (99, "Mail"),
	"tg-appsupport.dmg": (110, "Telegram"),
}
for name, (size, source) in controls.items():
	check(name in row_map, f"missing control candidate: {name}")
	if name in row_map:
		check(row_map[name]["source"] == source,
			f"{name} source {row_map[name]['source']} != {source}")

# Boundary: the Backup sibling must not be read as a Telegram root.
check("backup.dmg" in row_map, "missing boundary fixture backup.dmg")
if "backup.dmg" in row_map:
	check(row_map["backup.dmg"]["source"] != "Telegram",
		f"boundary Backup dir mislabeled Telegram: {row_map['backup.dmg']}")

# Accepted installer ZIP is listed; plain/corrupt/symlink/external are skipped.
check("installer.zip" in row_map, "accepted installer ZIP not listed")
for skipped in ["plain.zip", "corrupt.zip", "linked-file.dmg", "excluded.dmg"]:
	check(skipped not in row_map, f"skipped item leaked: {skipped}")

# Gated gap: Downloads/Telegram Desktop should display Telegram, but the
# relabel is a user-visible change pending written maintainer approval.
if "tg-in-dl.dmg" in row_map:
	current = row_map["tg-in-dl.dmg"]["source"]
	if current != "Telegram":
		gaps.append(
			f"tg-in-dl.dmg (~/Downloads/Telegram Desktop) displays '{current}'; "
			f"contract expects 'Telegram'. Label change held for maintainer approval.")
else:
	gaps.append("tg-in-dl.dmg not listed from the Downloads/Telegram Desktop root")

# Boundary recheck probe.
boundary = read("f107-boundary.dump")
bmeta = [l for l in boundary if l.startswith("META:")]
check(any("collect_rc=0" in m for m in bmeta), f"boundary collect failed: {bmeta}")
plan_meta = [m for m in bmeta if "plan_count=" in m]
plan_count = int(re.search(r"plan_count=(\d+)", plan_meta[0]).group(1)) if plan_meta else -1
check(plan_count == 3, f"boundary plan should hold 3 candidates, got {plan_count}")
fails = [l[5:] for l in boundary if l.startswith("FAIL:")]
check(any("mutate.dmg" in f and "changed since scan" in f for f in fails),
	f"boundary did not flag mutated file: {fails}")
check(any("vanish.dmg" in f and "missing" in f for f in fails),
	f"boundary did not flag vanished file: {fails}")
check(not any("good.dmg" in f for f in fails), "good candidate wrongly failed")
pres = [l[8:] for l in boundary if l.startswith("PRESENT:")]
check("good.dmg" in pres, "good.dmg removed in dry-run")
check("mutate.dmg" in pres, "mutate.dmg removed in dry-run")

# Producer failure discards the whole list.
failure = read("f107-failure.dump")
fmeta = [l for l in failure if l.startswith("META:")][0]
fcount = int(re.search(r"count=(\d+)", fmeta).group(1))
check("collect_rc=4" in fmeta, f"failure should exit scan-failed (4), got {fmeta}")
check(fcount == 0, f"failure left a partial list: {fcount}")
check(len([l for l in failure if l.startswith("ROW:")]) == 0,
	"failure published a discarded prefix")

summary = {
	"branch": branch,
	"head": head,
	"formal_rows": row_map,
	"boundary_failures": fails,
	"failure_meta": fmeta,
	"gaps": gaps,
	"failures": failures,
}
with open(os.path.join(ev, "f107-source-label-summary.json"), "w", encoding="utf-8") as fh:
	json.dump(summary, fh, indent=2, ensure_ascii=False)

if failures:
	print("[verify-f107-source-label] FAIL:")
	for f in failures:
		print("  -", f)
	sys.exit(1)
print("[verify-f107-source-label] PASS (non-gated behaviors); gaps:")
for g in gaps:
	print("  -", g)
PY

cp "$RUN_DIR/happy.out" "$EV_DIR/happy.out"
cp "$RUN_DIR/happy.err" "$EV_DIR/happy.err"
cp "$RUN_DIR/f107-boundary.dump" "$EV_DIR/f107-boundary.dump"
cp "$RUN_DIR/f107-failure.dump" "$EV_DIR/f107-failure.dump"

echo "[verify-f107-source-label] evidence=$EV_DIR"
echo "[verify-f107-source-label] scratch=$RUN_DIR"
