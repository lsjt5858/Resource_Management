#!/usr/bin/env python3
"""Offline, isolated verification batch for F111 (main menu + entry/alias)
and F112 (history over isolated audit logs, limit 1-200, JSON, untrusted-data
degradation, no restore path).

Usage:
    python3 -B scripts/verify-batch-menu-history.py [output-dir] [repo-root]

Conventions (mirror scripts/verify-f099.py):
- Every run gets a fresh throwaway HOME under a retained run-* directory; the
  real ~/Library/Logs/mole audit logs are never read or printed.
- PATH is prefixed with a stub dir that fails fast on network tools; no
  install, foreground launch, cleanup, privilege escalation, commit, remote
  change, or hook is performed.
- The production `mole` and `mo` entrypoints are invoked directly. Menu
  write-system actions (clean/uninstall/optimize/analyze/status/touchid/
  update) are never triggered: only q / EOF / m (help) / v (version) keys are
  sent in the hidden PTY.

Each item writes its captured stdout/stderr/rc under evidence/ and the final
summary lists PASS/FAIL with a one-line evidence note. Exit 1 on any failure.
"""

import fcntl
import json
import os
from pathlib import Path
import pty
import select
import subprocess
import sys
import tempfile
import termios
import time
import uuid

SCRIPT_DIR = Path(__file__).resolve().parent
DEFAULT_REPO = SCRIPT_DIR.parent

RESULTS = []
EVIDENCE = None


def record(item, label, ok, note, stdout=b"", stderr=b"", rc=None):
    RESULTS.append((item, label, ok, note))
    if EVIDENCE is not None:
        d = EVIDENCE / "evidence"
        d.mkdir(parents=True, exist_ok=True)
        (d / f"{item}.out").write_bytes(stdout or b"")
        (d / f"{item}.err").write_bytes(stderr or b"")
        (d / f"{item}.rc").write_text("" if rc is None else str(rc) + "\n")
        (d / f"{item}.note").write_text(note + "\n")
    status = "PASS" if ok else "FAIL"
    print(f"[{status}] {item} {label} -- {note}", flush=True)


def make_env(home, tmpdir):
    stub = EVIDENCE / "stub-bin"
    stub.mkdir(parents=True, exist_ok=True)
    for tool in ("curl", "wget"):
        p = stub / tool
        p.write_text("#!/bin/sh\nexit 7\n")
        p.chmod(0o700)
    return {
        "PATH": f"{stub}:/usr/bin:/bin:/usr/sbin:/sbin",
        "HOME": str(home),
        "TMPDIR": str(tmpdir) + "/",
        "MOLE_TEST_MODE": "1",
        "MOLE_TEST_NO_AUTH": "1",
        "MO_NO_OPLOG": "1",
        "LC_ALL": "C",
        "TERM": "xterm-256color",
    }


def run_cli(repo, env, args, timeout=30, stdin_devnull=True):
    cmd = [str(repo / args[0])] + args[1:]
    stdin = subprocess.DEVNULL if stdin_devnull else subprocess.PIPE
    p = subprocess.run(cmd, stdin=stdin, capture_output=True, timeout=timeout, env=env)
    return p.returncode, p.stdout, p.stderr


def run_pty(repo, env, keys=b"", wait_menu=True, menu_marker=b"Q Quit", timeout=15, eof=False):
    """Start the production entrypoint on a hidden PTY; return rc, output bytes.

    eof=True closes the master after the initial drain, which delivers EOF to
    the child's stdin (no key is sent).
    """
    master, slave = pty.openpty()
    p = subprocess.Popen(
        [str(repo / "mole")],
        stdin=slave, stdout=slave, stderr=slave, env=env,
        preexec_fn=lambda: (os.setsid(), fcntl.ioctl(0, termios.TIOCSCTTY, 0)),
        close_fds=True,
    )
    os.close(slave)
    out = bytearray()
    deadline = time.monotonic() + timeout
    if wait_menu:
        while menu_marker not in out and time.monotonic() < deadline:
            if select.select([master], [], [], 0.05)[0]:
                try:
                    out += os.read(master, 65536)
                except OSError:
                    break
    if eof:
        time.sleep(0.2)
        os.close(master)
        master = -1
    elif keys:
        os.write(master, keys)
    while p.poll() is None and time.monotonic() < deadline:
        if master >= 0 and select.select([master], [], [], 0.05)[0]:
            try:
                out += os.read(master, 65536)
            except OSError:
                break
    if p.poll() is None:
        p.terminate()
        try:
            p.wait(timeout=3)
        except subprocess.TimeoutExpired:
            p.kill()
    if master >= 0:
        try:
            os.close(master)
        except OSError:
            pass
    return p.returncode, bytes(out)


def fixture_home(home):
    logs = home / "Library/Logs/mole"
    logs.mkdir(parents=True, exist_ok=True)
    return logs


def write_raw(path, data: bytes):
    path.write_bytes(data)


def write_del(path, rows):
    path.write_text("\n".join(rows) + ("\n" if rows else ""))


# ---------------------------------------------------------------------------
# F111: entrypoints, aliases, interactive menu
# ---------------------------------------------------------------------------

def check_f111(repo, base_env):
    # F111-A1 entrypoints exist and are executable; mo forwards to mole.
    mole, mo = repo / "mole", repo / "mo"
    ok = mole.is_file() and os.access(mole, os.X_OK) and mo.is_file() and os.access(mo, os.X_OK)
    record("F111-A1", "entrypoints mole/mole executable", ok,
           f"mole={mole.is_file()}, mo={mo.is_file()}", )

    mo_text = mo.read_text()
    ok = "exec" in mo_text and "mole" in mo_text
    record("F111-A1b", "mo forwards args to mole", ok,
           "mo execs the sibling mole entrypoint" if ok else "mo forward missing")

    help_forms = ["help", "--help", "-h"]
    version_forms = ["version", "--version", "-V"]
    for entry in ("mole", "mo"):
        for form in help_forms:
            rc, out, err = run_cli(repo, base_env, [entry, form])
            body = out.decode(errors="replace")
            ok = rc == 0 and "clean" in body.lower() and "uninstall" in body.lower()
            record(f"F111-A2-{entry}-{form}", "help alias", ok,
                   f"rc={rc}; usage lists clean/uninstall", out, err, rc)
        for form in version_forms:
            rc, out, err = run_cli(repo, base_env, [entry, form])
            body = out.decode(errors="replace")
            ok = rc == 0 and "Mole version" in body
            record(f"F111-A3-{entry}-{form}", "version alias", ok,
                   f"rc={rc}; {'version line present' if ok else 'no version line'}", out, err, rc)

    # No-arg, non-TTY: menu reads EOF and exits cleanly.
    home = Path(tempfile.mkdtemp(dir=EVIDENCE, prefix="home-"))
    env = dict(base_env, HOME=str(home))
    rc, out, err = run_cli(repo, env, ["mole"], stdin_devnull=True)
    ok = rc == 0
    record("F111-A4", "no-arg non-TTY exits clean on EOF", ok, f"rc={rc}", out, err, rc)

    # PTY: menu renders the five options + Quit; q restores cursor and exits 0.
    home = Path(tempfile.mkdtemp(dir=EVIDENCE, prefix="home-"))
    env = dict(base_env, HOME=str(home))
    rc, out = run_pty(repo, env, keys=b"q")
    text = out.decode(errors="replace")
    markers = ["Clean", "Uninstall", "Optimize", "Analyze", "Status", "Q Quit"]
    missing = [m for m in markers if m not in text]
    ok = rc == 0 and not missing and "\033[?25h" in text
    record("F111-A5", "PTY menu renders options; q exits with cursor restored", ok,
           f"rc={rc}; missing={missing}; cursor-restore={'yes' if chr(27)+'[?25h' in text else 'no'}",
           out, b"", rc)

    # PTY: v shows the version screen (read-only), exits 0.
    home = Path(tempfile.mkdtemp(dir=EVIDENCE, prefix="home-"))
    env = dict(base_env, HOME=str(home))
    rc, out = run_pty(repo, env, keys=b"v")
    text = out.decode(errors="replace")
    ok = rc == 0 and "Mole version" in text
    record("F111-A6-v", "PTY Version shortcut shows version", ok, f"rc={rc}", out, b"", rc)

    # PTY: m shows the help screen (read-only), exits 0.
    home = Path(tempfile.mkdtemp(dir=EVIDENCE, prefix="home-"))
    env = dict(base_env, HOME=str(home))
    rc, out = run_pty(repo, env, keys=b"m")
    text = out.decode(errors="replace")
    ok = rc == 0 and "clean" in text.lower()
    record("F111-A6-m", "PTY More shortcut shows help", ok, f"rc={rc}", out, b"", rc)

    # PTY: closing stdin (EOF) exits 0, no spin/hang.
    home = Path(tempfile.mkdtemp(dir=EVIDENCE, prefix="home-"))
    env = dict(base_env, HOME=str(home))
    rc, out = run_pty(repo, env, eof=True)
    ok = rc == 0
    record("F111-A7", "PTY terminal hangup after render exits cleanly", ok, f"rc={rc}", out, b"", rc)

    # Static router guard: every alias form is mapped in the production router.
    router = mole.read_text()
    ok = all(
        token in router
        for token in ('"help" | "--help" | "-h"', '"version" | "--version" | "-V"')
    )
    record("F111-A8", "router maps help/version alias forms", ok,
           "case branches present in mole router" if ok else "alias branch missing")


# ---------------------------------------------------------------------------
# F112: history over isolated audit logs
# ---------------------------------------------------------------------------

def check_f112(repo, base_env):
    home = Path(tempfile.mkdtemp(dir=EVIDENCE, prefix="home-"))
    logs = fixture_home(home)
    env = dict(base_env, HOME=str(home))

    # B1: canonical fixture renders text and parseable JSON.
    write_raw(logs / "operations.log",
              b"# ========== clean session started at 2026-05-24 10:00:00 ==========\n"
              b"[2026-05-24 10:00:01] [clean] REMOVED /tmp/cache one (2KB)\n"
              b"# ========== clean session ended at 2026-05-24 10:00:05, 1 items, 2KB ==========\n")
    write_del(logs / "deletions.log",
              ["2026-05-24T10:00:02+0000\ttrash\t4\tok\t/tmp/Old App.app"])

    rc, out, err = run_cli(repo, env, ["mole", "history"])
    ok = rc == 0 and "Recent sessions" in out.decode(errors="replace")
    record("F112-B1-text", "history text mode over isolated logs", ok, f"rc={rc}", out, err, rc)

    rc, out, err = run_cli(repo, env, ["mole", "history", "--json"])
    try:
        doc = json.loads(out.decode())
        ok = rc == 0 and {"logs", "limit", "sessions", "deletions"} <= set(doc)
    except Exception as exc:  # noqa: BLE001 - evidence capture
        doc = None
        ok = False
        record("F112-B1-json", "history --json parseable schema", False, f"json error: {exc}", out, err, rc)
    else:
        record("F112-B1-json", "history --json parseable schema", ok,
               f"rc={rc}; sessions={len(doc['sessions'])}; deletions={len(doc['deletions'])}",
               out, err, rc)

    # Same read path through the mo alias; history help answers on the alias.
    rc, out, err = run_cli(repo, env, ["mo", "history", "--json"])
    try:
        doc = json.loads(out.decode())
        ok = rc == 0 and len(doc["sessions"]) == 1
    except Exception as exc:  # noqa: BLE001 - evidence capture
        record("F112-B1-mo", "mo history --json", False, f"json error: {exc}", out, err, rc)
    else:
        record("F112-B1-mo", "mo history --json", ok,
               f"rc={rc}; sessions={len(doc['sessions'])}", out, err, rc)
    rc, out, err = run_cli(repo, env, ["mo", "history", "--help"])
    ok = rc == 0 and "--limit" in out.decode() and "--json" in out.decode()
    record("F112-B1-help", "mo history --help", ok, f"rc={rc}", out, err, rc)

    # B2: limit boundaries 1-200 accepted; outside/invalid rejected rc!=0, no stdout.
    for lim in ("1", "200"):
        rc, out, err = run_cli(repo, env, ["mole", "history", "--limit", lim, "--json"])
        ok = rc == 0 and json.loads(out.decode())["limit"] == int(lim)
        record(f"F112-B2-accept-{lim}", f"--limit {lim} accepted", ok, f"rc={rc}", out, err, rc)
    for lim in ("0", "201", "nope", "-5", "999999999999999999999999"):
        rc, out, err = run_cli(repo, env, ["mole", "history", "--limit", lim])
        ok = rc != 0 and not out.strip() and err.strip()
        record(f"F112-B2-reject-{lim}", f"--limit {lim} rejected", ok,
               f"rc={rc}; stderr={err.decode(errors='replace').strip()[:60]}", out, err, rc)

    # B3: default limit is 20 in JSON.
    rc, out, err = run_cli(repo, env, ["mole", "history", "--json"])
    try:
        ok = json.loads(out.decode())["limit"] == 20
    except Exception:
        ok = False
    record("F112-B3", "default limit 20", ok, f"rc={rc}", out, err, rc)

    # B4: rotated .old and current regular files are both read, .old first.
    home = Path(tempfile.mkdtemp(dir=EVIDENCE, prefix="home-"))
    logs = fixture_home(home)
    env_old = dict(base_env, HOME=str(home))
    write_raw(logs / "operations.log.old",
              b"# ========== clean session started at 2026-05-24 10:00:00 ==========\n"
              b"[2026-05-24 10:00:01] [clean] REMOVED /tmp/old (1KB)\n"
              b"# ========== clean session ended at 2026-05-24 10:00:02, 1 items, 1KB ==========\n")
    write_raw(logs / "operations.log",
              b"# ========== purge session started at 2026-05-24 12:00:00 ==========\n"
              b"[2026-05-24 12:00:01] [purge] REMOVED /tmp/new (1KB)\n"
              b"# ========== purge session ended at 2026-05-24 12:00:02, 1 items, 1KB ==========\n")
    write_del(logs / "deletions.log", [])
    rc, out, err = run_cli(repo, env_old, ["mole", "history", "--json"])
    doc = json.loads(out.decode())
    cmds = [s["command"] for s in doc["sessions"]]
    ok = rc == 0 and cmds == ["purge", "clean"]
    record("F112-B4", "rotation: .old before current, both retained", ok,
           f"rc={rc}; order={cmds}", out, err, rc)

    # B5a: untrusted legacy rows are dropped; legacy attribution degrades;
    # malformed UTF-8 is replaced with U+FFFD in JSON.
    home = Path(tempfile.mkdtemp(dir=EVIDENCE, prefix="home-"))
    logs = fixture_home(home)
    env_leg = dict(base_env, HOME=str(home))
    legacy = (
        b"[2026-05-24 10:02:02] [clean run=bad token] REMOVED /tmp/invalid-space\n"
        b"[2026-05-24 10:02:03] [clean run=] REMOVED /tmp/invalid-empty\n"
        b"# ========== cl\xffean session started at 2026-05-24 10:00:00 ==========\n"
        b"[2026-05-24 10:00:01] [cl\xffean] SKIPPED /kept (whitelist)\n"
        b"garbage line that no parser accepts\n"
        b"[2026-05-24 10:00:02] [clean] REMOVED /tmp/real (1KB)\n"
    )
    write_raw(logs / "operations.log", legacy)
    write_del(logs / "deletions.log", [])
    rc, out, err = run_cli(repo, env_leg, ["mole", "history", "--json"])
    doc = json.loads(out.decode())
    sessi = doc["sessions"]
    leaked = [s for s in sessi if "/tmp/invalid" in json.dumps(s, ensure_ascii=False)]
    legacy_attr = all(s["attribution"] in ("command", "ambiguous") for s in sessi)
    ok = rc == 0 and not leaked and legacy_attr and any("\ufffd" in s["command"] for s in sessi)
    record("F112-B5a", "invalid identities/rows dropped; legacy attribution; U+FFFD", ok,
           f"rc={rc}; sessions={[s['command'] for s in sessi]}", out, err, rc)

    # B5b: symlinked operations.log must not escape the isolated log location.
    home = Path(tempfile.mkdtemp(dir=EVIDENCE, prefix="home-"))
    logs = fixture_home(home)
    outside = Path(tempfile.mkdtemp(dir=EVIDENCE, prefix="outside-"))
    outside_log = outside / "operations.log"
    outside_log.write_text(
        "# ========== clean session started at 2026-05-24 10:00:00 ==========\n"
        "[2026-05-24 10:00:01] [clean] REMOVED /tmp/outside-leak (1KB)\n")
    (logs / "operations.log").symlink_to(outside_log)
    write_del(logs / "deletions.log", [])
    env_sym = dict(base_env, HOME=str(home))
    rc, out, err = run_cli(repo, env_sym, ["mole", "history", "--json"])
    doc = json.loads(out.decode())
    ok = rc == 0 and len(doc["sessions"]) == 0 and b"outside-leak" not in out and not err.strip()
    record("F112-B5b", "symlinked operations.log skipped (no escape, no diagnostic)", ok,
           f"rc={rc}; sessions={len(doc['sessions'])}; stderr={err.decode(errors='replace').strip()[:40]}",
           out, err, rc)

    # B5c: symlinked .old must not be read twice.
    home = Path(tempfile.mkdtemp(dir=EVIDENCE, prefix="home-"))
    logs = fixture_home(home)
    write_raw(logs / "operations.log",
              b"# ========== clean session started at 2026-05-24 10:00:00 ==========\n"
              b"[2026-05-24 10:00:01] [clean] REMOVED /tmp/one (1KB)\n")
    (logs / "operations.log.old").symlink_to(logs / "operations.log")
    write_del(logs / "deletions.log", [])
    env_old_sym = dict(base_env, HOME=str(home))
    rc, out, err = run_cli(repo, env_old_sym, ["mole", "history", "--json"])
    doc = json.loads(out.decode())
    ok = rc == 0 and len(doc["sessions"]) == 1
    record("F112-B5c", "symlinked operations.log.old not double-read", ok,
           f"rc={rc}; sessions={len(doc['sessions'])}", out, err, rc)

    # B5d: unreadable regular operations log degrades to empty, silently.
    home = Path(tempfile.mkdtemp(dir=EVIDENCE, prefix="home-"))
    logs = fixture_home(home)
    locked = logs / "operations.log"
    write_raw(locked,
              b"# ========== clean session started at 2026-05-24 10:00:00 ==========\n"
              b"[2026-05-24 10:00:01] [clean] REMOVED /tmp/locked (1KB)\n")
    locked.chmod(0o000)
    write_del(logs / "deletions.log", [])
    env_ro = dict(base_env, HOME=str(home))
    rc, out, err = run_cli(repo, env_ro, ["mole", "history", "--json"])
    locked.chmod(0o644)
    doc = json.loads(out.decode())
    ok = rc == 0 and len(doc["sessions"]) == 0 and not err.strip()
    record("F112-B5d", "unreadable operations log degrades empty, silent", ok,
           f"rc={rc}; sessions={len(doc['sessions'])}; stderr={err.decode(errors='replace').strip()[:40]}",
           out, err, rc)

    # B5e: symlinked deletions.log skipped (existing parity, kept under guard).
    home = Path(tempfile.mkdtemp(dir=EVIDENCE, prefix="home-"))
    logs = fixture_home(home)
    outside = Path(tempfile.mkdtemp(dir=EVIDENCE, prefix="outside-"))
    outside_del = outside / "deletions.log"
    outside_del.write_text("2026-05-24T10:00:02+0000\ttrash\t4\tok\t/tmp/outside\n")
    (logs / "deletions.log").symlink_to(outside_del)
    write_raw(logs / "operations.log", b"")
    env_dsym = dict(base_env, HOME=str(home))
    rc, out, err = run_cli(repo, env_dsym, ["mole", "history", "--json"])
    doc = json.loads(out.decode())
    ok = rc == 0 and len(doc["deletions"]) == 0
    record("F112-B5e", "symlinked deletions.log skipped", ok,
           f"rc={rc}; deletions={len(doc['deletions'])}", out, err, rc)

    # B6: history creates no audit logs when none exist; no restore/recover/undo
    # action exists in the history dispatch or help.
    home = Path(tempfile.mkdtemp(dir=EVIDENCE, prefix="home-"))
    env_empty = dict(base_env, HOME=str(home))
    rc, out, err = run_cli(repo, env_empty, ["mole", "history", "--json"])
    logs_dir = home / "Library/Logs/mole"
    created = sorted(p.name for p in logs_dir.glob("*")) if logs_dir.is_dir() else []
    ok = rc == 0 and not created
    record("F112-B6a", "history does not create audit logs", ok,
           f"rc={rc}; created={created}", out, err, rc)

    bin_hist = (repo / "bin/history.sh").read_text()
    core_hist = (repo / "lib/core/history.sh").read_text()
    # The exposed dispatcher must offer no file-recovery action. The core
    # `history_restore_parked_session` identifier restores an in-memory parked
    # parser session, not a deleted file, so it is excluded from this scan.
    banned = [w for w in ("restore", "recover", "rollback", "undo") if w in bin_hist.lower()]
    parked = "history_restore_parked_session" in core_hist
    ok = not banned and "Review recent Mole operation" in bin_hist and parked
    record("F112-B6b", "no exposed restore/recover/undo action; review-only wording", ok,
           f"dispatcher_banned={banned}; parked-session restore internal only={parked}")

    # B7: text mode escapes legacy raw control bytes in audit rows; JSON keeps
    # the escaped spellings too. Mirrors the bats control-byte cases.
    home = Path(tempfile.mkdtemp(dir=EVIDENCE, prefix="home-"))
    logs = fixture_home(home)
    write_raw(logs / "operations.log",
              b"# ========== clean session started at 2026-05-24 10:00:00 ==========\n"
              b"[2026-05-24 10:00:01] [clean] REMOVED /tmp/cache one (2KB)\n")
    write_del(logs / "deletions.log", [
        "2026-05-24T10:00:03+0000\x1b[2J\ttrash\t4\tok\t/tmp/evil\x1b[31mRED\rend",
    ])
    env_esc = dict(base_env, HOME=str(home))
    rc, out, err = run_cli(repo, env_esc, ["mole", "history"])
    text = out.decode(errors="replace")
    ok = rc == 0 and "/tmp/evil\\x1b[31mRED\\rend" in text and "\\x1b[2J" in text
    record("F112-B7", "text mode escapes legacy control bytes", ok, f"rc={rc}", out, err, rc)


def main():
    global EVIDENCE
    repo = Path(sys.argv[2]).resolve() if len(sys.argv) > 2 else DEFAULT_REPO
    out_root = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else (repo / "scripts/.verify-batch-menu-history")
    out_root.mkdir(parents=True, exist_ok=True)
    EVIDENCE = out_root / ("run-" + uuid.uuid4().hex)
    EVIDENCE.mkdir(mode=0o700)

    home = Path(tempfile.mkdtemp(dir=EVIDENCE, prefix="home-"))
    tmpdir = Path(tempfile.mkdtemp(dir=EVIDENCE, prefix="tmp-"))
    base_env = make_env(home, tmpdir)

    print(f"Repo: {repo}", flush=True)
    print(f"Retained evidence: {EVIDENCE}", flush=True)

    check_f111(repo, base_env)
    check_f112(repo, base_env)

    failed = [r for r in RESULTS if not r[2]]
    print("\n=== Summary ===")
    for item, label, ok, note in RESULTS:
        print(f"{'PASS' if ok else 'FAIL'}  {item}  {label}")
    print(f"\n{len(RESULTS) - len(failed)}/{len(RESULTS)} passed")
    if failed:
        print(f"{len(failed)} failed:", ", ".join(r[0] for r in failed))
        sys.exit(1)


if __name__ == "__main__":
    main()
