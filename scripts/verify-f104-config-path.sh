#!/bin/bash
# F104 purge --paths config-path regression (isolated, dry-run only).
#
# Scope: the shared purge config path used by `mo purge --paths` (editor UI),
# ensure_config_template, load_purge_config and write_purge_config. This script
# proves the read/write file is one and the same through the formal router CLI,
# and re-checks scope, six-level depth, zero-size inclusion and refusal on a
# broken config.
#
# Cases:
#   C1 normal      formal `--paths` writes the shared config; dry-run honors the
#                  configured scope, depth 2/6 in, depth 7 and the unconfigured
#                  sibling out; 0B candidate only with --include-empty.
#   C2 override    a stray PURGE_PATHS_CONFIG in the environment must not move
#                  the editor UI off the shared constant; no second config
#                  file is created and the shared file keeps being the loaded
#                  scope.
#   C3 directory   config path is a directory: formal run refuses, does not
#                  rewrite or discover over it.
#   C4 broken link config path is a broken symlink: formal run refuses.
#   C5 comments-only config stays comments-only; discovery does not replace it.
#
# All fixtures live under a fresh mktemp run directory. Real home and daily-use
# data are not touched; every purge invocation is dry-run. No privilege, no
# install, no network, no commit/hook.
#
# Usage:
#   ./scripts/verify-f104-config-path.sh [existing-output-parent]
#
# Exit 0 only when every assertion passes.

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/.." && pwd -P)"

OUT_PARENT="${1:-${MOLE_F104_CONFIG_OUT:-/tmp}}"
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

RUN_DIR="$(mktemp -d "$OUT_PARENT/f104-config-run-XXXXXX")"
EV_DIR="$PROJECT_ROOT/review/f104-config-path"
mkdir -p "$EV_DIR" "$RUN_DIR/tmp"

echo "[verify-f104-config-path] project=$PROJECT_ROOT"
echo "[verify-f104-config-path] branch=$BRANCH head=$HEAD_SHA"
echo "[verify-f104-config-path] run dir=$RUN_DIR"

write_blob() { # path size
	local path="$1" size="$2"
	mkdir -p "$(dirname "$path")"
	printf '%*s' "$size" "" | tr ' ' 'x' > "$path"
}

make_fixtures() { # home
	local home="$1"
	mkdir -p "$home/.config/mole" "$home/.cache"
	# rootA: depth 2, depth 6, depth 7, and an empty 0B candidate.
	mkdir -p "$home/rootA/proj1/target" "$home/rootA/x/a/b/c/d/target" \
		"$home/rootA/x/a/b/c/d/e/target" "$home/rootA/empty/target"
	# rootB: configured-scope sibling that must stay out.
	mkdir -p "$home/rootB/proj2/target"
	printf '[package]\nname="proj1"\nversion="0.1.0"\n' > "$home/rootA/proj1/Cargo.toml"
	printf '[package]\nname="deep"\nversion="0.1.0"\n' > "$home/rootA/x/a/b/c/d/Cargo.toml"
	printf '[package]\nname="deep7"\nversion="0.1.0"\n' > "$home/rootA/x/a/b/c/d/e/Cargo.toml"
	printf '[package]\nname="proj2"\nversion="0.1.0"\n' > "$home/rootB/proj2/Cargo.toml"
	write_blob "$home/rootA/proj1/target/junk.bin" 5000
	write_blob "$home/rootA/x/a/b/c/d/target/junk.bin" 5000
	write_blob "$home/rootA/x/a/b/c/d/e/target/junk.bin" 5000
	write_blob "$home/rootB/proj2/target/junk.bin" 5000
	touch -t 202001010101 \
		"$home/rootA" "$home/rootA/proj1" "$home/rootA/proj1/Cargo.toml" "$home/rootA/proj1/target" \
		"$home/rootA/proj1/target/junk.bin" "$home/rootA/x" "$home/rootA/x/a" "$home/rootA/x/a/b" \
		"$home/rootA/x/a/b/c" "$home/rootA/x/a/b/c/d" "$home/rootA/x/a/b/c/d/Cargo.toml" \
		"$home/rootA/x/a/b/c/d/target" "$home/rootA/x/a/b/c/d/target/junk.bin" \
		"$home/rootA/x/a/b/c/d/e" "$home/rootA/x/a/b/c/d/e/Cargo.toml" \
		"$home/rootA/x/a/b/c/d/e/target" "$home/rootA/x/a/b/c/d/e/target/junk.bin" \
		"$home/rootA/empty" "$home/rootA/empty/target" \
		"$home/rootB" "$home/rootB/proj2" "$home/rootB/proj2/Cargo.toml" \
		"$home/rootB/proj2/target" "$home/rootB/proj2/target/junk.bin"
}

# Editor stub: records the path it was handed, then writes the scope line.
EDITOR_STUB="$RUN_DIR/editor.sh"
cat > "$EDITOR_STUB" <<'EOF'
#!/bin/bash
echo "$1" >> "$EDITOR_ARG_LOG"
printf '~/rootA\n' > "$1"
EOF
chmod +x "$EDITOR_STUB"

run_cli() { # home label [extra env var=val] -- mole args...
	local home="$1" label="$2"; shift 2
	local -a extra=()
	while [[ $# -gt 0 && "$1" != "--" ]]; do extra+=("$1"); shift; done
	shift
	env HOME="$home" TMPDIR="$RUN_DIR/tmp" MOLE_TEST_NO_AUTH=1 MO_NO_OPLOG=1 \
		XDG_CACHE_HOME="$home/.cache" PATH=/usr/bin:/bin MO_USE_FIND=1 \
		EDITOR="$EDITOR_STUB" EDITOR_ARG_LOG="$EDITOR_ARG_LOG" ${extra[@]-} \
		"$PROJECT_ROOT/mole" "$@" > "$RUN_DIR/$label.out" 2> "$RUN_DIR/$label.err" \
		|| echo "$?" > "$RUN_DIR/$label.rc"
	[[ -f "$RUN_DIR/$label.rc" ]] || echo 0 > "$RUN_DIR/$label.rc"
}

# ---- C1: normal formal --paths then two dry-run scans -----------------------
HOME_C1="$RUN_DIR/home-c1"
make_fixtures "$HOME_C1"
EDITOR_ARG_LOG="$RUN_DIR/c1-arg.log"
: > "$EDITOR_ARG_LOG"
run_cli "$HOME_C1" c1-paths -- purge --paths
run_cli "$HOME_C1" c1-default -- purge --dry-run
run_cli "$HOME_C1" c1-include -- purge --dry-run --include-empty

# ---- C2: stray PURGE_PATHS_CONFIG must not relocate the editor -------------
HOME_C2="$RUN_DIR/home-c2"
make_fixtures "$HOME_C2"
printf '~/rootB\n' > "$HOME_C2/.config/mole/purge_paths"
EDITOR_ARG_LOG="$RUN_DIR/c2-arg.log"
: > "$EDITOR_ARG_LOG"
run_cli "$HOME_C2" c2-paths \
	"PURGE_PATHS_CONFIG=$HOME_C2/custom.conf" -- purge --paths
run_cli "$HOME_C2" c2-dry -- purge --dry-run

# ---- C3: config path is a directory -----------------------------------------
HOME_C3="$RUN_DIR/home-c3"
make_fixtures "$HOME_C3"
rm -f "$HOME_C3/.config/mole/purge_paths"
mkdir "$HOME_C3/.config/mole/purge_paths"
run_cli "$HOME_C3" c3-error -- purge --dry-run

# ---- C4: config path is a broken symlink -----------------------------------
HOME_C4="$RUN_DIR/home-c4"
make_fixtures "$HOME_C4"
ln -s "$HOME_C4/unmounted/purge_paths" "$HOME_C4/.config/mole/purge_paths"
run_cli "$HOME_C4" c4-error -- purge --dry-run

# ---- C5: comments-only config must not be replaced by discovery ------------
HOME_C5="$RUN_DIR/home-c5"
make_fixtures "$HOME_C5"
cat > "$HOME_C5/.config/mole/purge_paths" <<'EOF'
# Mole Purge Paths - Directories to scan for project artifacts
# Add one path per line (supports ~ for home directory)
# Delete all paths to use defaults
EOF
cp "$HOME_C5/.config/mole/purge_paths" "$RUN_DIR/c5-config.before"
run_cli "$HOME_C5" c5-comments -- purge --dry-run

# ---------------------------------------------------------------------------
# Assertions.
# ---------------------------------------------------------------------------
python3 - "$RUN_DIR" "$EV_DIR" "$BRANCH" "$HEAD_SHA" <<'PY'
import os, re, sys, json, hashlib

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
def check(cond, msg):
	if not cond:
		failures.append(msg)

def purge_rows(lines):
	rows = {}
	for ln in lines:
		ln = re.sub(r"\x1b\[[0-9;]*m", "", ln)
		m = re.search(r"\[DRY RUN\]\s+(.+?),\s+(\S+)", ln)
		if m:
			rows[m.group(1).strip()] = m.group(2)
	return rows

def endswith(rows, suf):
	return [p for p in rows if p.endswith(suf)]

# ---- C1: normal ------------------------------------------------------------
home1 = os.path.join(run, "home-c1")
default_cfg = os.path.join(home1, ".config/mole/purge_paths")
with open(default_cfg, encoding="utf-8") as fh:
	c1_config = fh.read()
c1_active = [l.strip() for l in c1_config.splitlines() if l.strip() and not l.startswith("#")]
check(c1_active == ["~/rootA"], f"C1 config active lines wrong: {c1_active}")

c1_args = [l.strip() for l in read("c1-arg.log") if l.strip()]
check(c1_args == [default_cfg], f"C1 editor handed the wrong config path: {c1_args}")

c1_default = purge_rows(read("c1-default.out"))
c1_include = purge_rows(read("c1-include.out"))
check(len(endswith(c1_default, "proj1/target")) == 1,
	f"C1 missed the depth-2 target: {sorted(c1_default)}")
check(len(endswith(c1_default, "x/a/b/c/d/target")) == 1,
	f"C1 missed the depth-6 target: {sorted(c1_default)}")
check(len(endswith(c1_default, "x/a/b/c/d/e/target")) == 0,
	"C1 depth-7 target leaked past the six-level limit")
check(len(endswith(c1_default, "rootB/proj2/target")) == 0,
	"C1 unconfigured sibling leaked into the scan")
check(len(endswith(c1_default, "empty/target")) == 0,
	"C1 default mode leaked the zero-size candidate")
check(len(endswith(c1_include, "empty/target")) == 1,
	f"C1 --include-empty missed the zero-size candidate: {sorted(c1_include)}")
check(len(endswith(c1_include, "rootB/proj2/target")) == 0,
	"C1 include mode leaked the unconfigured sibling")
for rel in ["rootA/proj1/target", "rootA/x/a/b/c/d/target",
		"rootA/x/a/b/c/d/e/target", "rootA/empty/target", "rootB/proj2/target"]:
	check(os.path.isdir(os.path.join(home1, rel)), f"C1 fixture removed: {rel}")

# ---- C2: env override ignored ----------------------------------------------
home2 = os.path.join(run, "home-c2")
default_cfg2 = os.path.join(home2, ".config/mole/purge_paths")
custom_cfg2 = os.path.join(home2, "custom.conf")
check(not os.path.exists(custom_cfg2),
	"C2 stray PURGE_PATHS_CONFIG created a second config file")
c2_args = [l.strip() for l in read("c2-arg.log") if l.strip()]
check(c2_args == [default_cfg2],
	f"C2 editor still followed the stray env override: {c2_args}")
with open(default_cfg2, encoding="utf-8") as fh:
	c2_config = fh.read()
c2_active = [l.strip() for l in c2_config.splitlines() if l.strip() and not l.startswith("#")]
check(c2_active == ["~/rootA"], f"C2 shared config not the loaded scope: {c2_active}")
c2_dry = purge_rows(read("c2-dry.out"))
check(len(endswith(c2_dry, "rootA/proj1/target")) == 1,
	f"C2 did not scan the configured rootA: {sorted(c2_dry)}")
check(len(endswith(c2_dry, "rootB/proj2/target")) == 0,
	"C2 pre-seeded rootB leaked through the stale config")

# ---- C3: directory config refuses, no rewrite ------------------------------
check(rc_of("c3-error") != "0", "C3 directory config should refuse non-zero")
c3_text = text("c3-error.out") + text("c3-error.err")
check("invalid path or broken link" in c3_text,
	f"C3 missing refusal message for directory config: {c3_text[:300]!r}")
c3_path = os.path.join(run, "home-c3/.config/mole/purge_paths")
check(os.path.isdir(c3_path), "C3 directory config path was replaced")
check(not os.listdir(c3_path), "C3 directory config was written into")

# ---- C4: broken symlink refuses --------------------------------------------
check(rc_of("c4-error") != "0", "C4 broken link should refuse non-zero")
c4_text = text("c4-error.out") + text("c4-error.err")
check("broken link" in c4_text, f"C4 missing broken-link refusal: {c4_text[:300]!r}")
check(os.path.islink(os.path.join(run, "home-c4/.config/mole/purge_paths")),
	"C4 broken symlink was replaced")

# ---- C5: comments-only config preserved -------------------------------------
with open(os.path.join(run, "home-c5/.config/mole/purge_paths"), encoding="utf-8") as fh:
	c5_after = fh.read()
c5_before = text("c5-config.before")
check(hashlib.sha256(c5_after.encode()).hexdigest() == hashlib.sha256(c5_before.encode()).hexdigest(),
	"C5 comments-only config was rewritten by discovery")
c5_rows = purge_rows(read("c5-comments.out"))
check(len(endswith(c5_rows, "rootA/proj1/target")) == 0,
	"C5 discovery scanned a non-default fixture root")

summary = {
	"branch": branch,
	"head": head,
	"c1_config_active": c1_active,
	"c1_editor_arg": c1_args,
	"c1_default_rows": c1_default,
	"c1_include_rows": c1_include,
	"c2_editor_arg": c2_args,
	"c2_config_active": c2_active,
	"c2_dry_rows": c2_dry,
	"c3_rc": rc_of("c3-error"),
	"c4_rc": rc_of("c4-error"),
	"c5_config_unchanged": c5_after == c5_before,
	"failures": failures,
}
with open(os.path.join(ev, "f104-config-path-summary.json"), "w", encoding="utf-8") as fh:
	json.dump(summary, fh, indent=2, ensure_ascii=False)

if failures:
	print("[verify-f104-config-path] FAIL:")
	for f in failures:
		print("  -", f)
	sys.exit(1)
print("[verify-f104-config-path] PASS: shared config path, scope, depth 6/7, 0B, refusal, env override ignored")
PY

cp "$RUN_DIR/c1-paths.out" "$EV_DIR/c1-paths.out"
cp "$RUN_DIR/c1-paths.err" "$EV_DIR/c1-paths.err"
cp "$RUN_DIR/c1-default.out" "$EV_DIR/c1-default.out"
cp "$RUN_DIR/c1-include.out" "$EV_DIR/c1-include.out"
cp "$RUN_DIR/c1-arg.log" "$EV_DIR/c1-editor-arg.log"
cp "$RUN_DIR/c2-paths.out" "$EV_DIR/c2-paths.out"
cp "$RUN_DIR/c2-dry.out" "$EV_DIR/c2-dry.out"
cp "$RUN_DIR/c2-arg.log" "$EV_DIR/c2-editor-arg.log"
cp "$RUN_DIR/c3-error.out" "$EV_DIR/c3-error.out"
cp "$RUN_DIR/c3-error.err" "$EV_DIR/c3-error.err"
cp "$RUN_DIR/c4-error.out" "$EV_DIR/c4-error.out"
cp "$RUN_DIR/c4-error.err" "$EV_DIR/c4-error.err"
cp "$RUN_DIR/c5-comments.out" "$EV_DIR/c5-comments.out"

echo "[verify-f104-config-path] evidence=$EV_DIR"
echo "[verify-f104-config-path] scratch=$RUN_DIR"
