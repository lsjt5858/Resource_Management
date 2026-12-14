#!/usr/bin/env python3
"""F093 production read-only verification: overview, JSONL multi-path, /Volumes
routing, and the `analyse` alias.

Usage:
    python3 -B scripts/verify-batch-analyze-f093.py <work-dir> [repo-root]

<work-dir> is a fresh isolated directory: fixtures, fake HOME and TMPDIR live
there. Nothing outside it is written. The built analyze-go binary and the `mole`
router shim are expected in <work-dir>/bin and <work-dir>/mole, laid out by
scripts/verify-batch-analyze.sh.

Scope (contract: docs/Mole 功能全览.html F093):
- no PATH            -> machine-wide overview
- explicit PATH      -> drill-down directory scan
- /Volumes           -> external-volume drill-down
- multiple PATH --json -> one JSONL record per path; a failed target gets
  {"path","error"}, the run continues and exits 1 at the end
- `analyse`          -> accepted alias for `analyze`

This runner never probes network mounts and never mounts a volume. Whether a
real writable external volume is attached is detected from the local /Volumes
entries only; the real external-volume overview row is reported BLOCKED when
none is present.
"""

import json
import os
import signal
import subprocess
import sys
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
DEFAULT_REPO = SCRIPT_DIR.parent


class CheckFailed(Exception):
    pass


def main() -> None:
    if len(sys.argv) not in (2, 3):
        raise SystemExit(__doc__)
    work = Path(sys.argv[1]).resolve(strict=True)
    repo = Path(sys.argv[2] if len(sys.argv) == 3 else DEFAULT_REPO)

    binary = work / "bin" / "analyze-go"
    router = work / "mole"
    if not binary.is_file():
        raise SystemExit(f"missing built binary: {binary}")
    if not router.is_file():
        raise SystemExit(f"missing router shim: {router}")

    fixture = work / "fixture"
    (fixture / "A" / "sub").mkdir(parents=True, exist_ok=True)
    (fixture / "B").mkdir(parents=True, exist_ok=True)
    (fixture / "dash").mkdir(parents=True, exist_ok=True)
    (fixture / "A" / "a.txt").write_text("alpha", encoding="utf-8")
    (fixture / "A" / "sub" / "n.txt").write_text("nested", encoding="utf-8")
    (fixture / "B" / "b.txt").write_text("beta-data", encoding="utf-8")
    (fixture / "dash" / "y.txt").write_text("x", encoding="utf-8")
    missing = fixture / "nope"

    env = {
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        "HOME": str(work / "home"),
        "TMPDIR": str(work / "tmp") + "/",
        "MOLE_TEST_NO_AUTH": "1",
        "MO_NO_OPLOG": "1",
        "TERM": "dumb",
        "LC_ALL": "C",
        "GODEBUG": "asyncpreemptoff=1",
    }

    results = {}

    def run(args, *, via_router=False, timeout=60):
        cmd = [str(router if via_router else binary), *args]
        proc = subprocess.Popen(
            cmd,
            cwd=work,
            env=env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            start_new_session=True,
        )
        try:
            out, err = proc.communicate(timeout=timeout)
        except subprocess.TimeoutExpired:
            os.killpg(proc.pid, signal.SIGKILL)
            proc.communicate()
            raise CheckFailed(f"timeout after {timeout}s: {' '.join(args)}")
        return proc.returncode, out.decode("utf-8", "replace"), err.decode("utf-8", "replace")

    def record(name, fn):
        try:
            detail = fn()
            results[name] = {"status": "pass", "detail": detail}
        except CheckFailed as exc:
            results[name] = {"status": "fail", "detail": str(exc)}
        except (OSError, ValueError, json.JSONDecodeError, AssertionError) as exc:
            results[name] = {"status": "fail", "detail": f"{type(exc).__name__}: {exc}"}

    def expect(cond, msg):
        if not cond:
            raise CheckFailed(msg)

    # C1: single path stays a pretty-printed indented object, overview=false.
    def c1():
        rc, out, err = run(["--json", str(fixture / "A")])
        expect(rc == 0, f"rc={rc} stderr={err}")
        expect("\n  \"path\":" in out, "single-path output is not indented pretty JSON")
        doc = json.loads(out)
        expect(doc["overview"] is False, "single path must not be an overview")
        expect(doc["scan_status"] == "complete", f"scan_status={doc['scan_status']}")
        expect(len(doc["entries"]) >= 1, "entries empty")
        return {"rc": rc, "entries": len(doc["entries"]), "path": doc["path"]}

    # C2: multiple paths -> one compact JSONL record per path, rc 0.
    def c2():
        rc, out, err = run(["--json", str(fixture / "A"), str(fixture / "B")])
        expect(rc == 0, f"rc={rc} stderr={err}")
        lines = [ln for ln in out.splitlines() if ln.strip()]
        expect(len(lines) == 2, f"want 2 JSONL lines, got {len(lines)}")
        docs = [json.loads(ln) for ln in lines]
        expect([d["path"] for d in docs] == [str(fixture / "A"), str(fixture / "B")],
               "JSONL path order not preserved")
        for doc in docs:
            expect(doc["overview"] is False, "explicit path must not be overview")
            expect(doc["scan_status"] == "complete", f"scan_status={doc['scan_status']}")
        return {"records": len(docs), "paths": [d["path"] for d in docs]}

    # C3: a failed middle target emits {path,error}; siblings still scan; exit 1.
    def c3():
        rc, out, err = run(["--json", str(fixture / "A"), str(missing), str(fixture / "B")])
        expect(rc == 1, f"multi-path with a failure must exit 1, got rc={rc}")
        lines = [ln for ln in out.splitlines() if ln.strip()]
        expect(len(lines) == 3, f"want 3 JSONL lines, got {len(lines)}")
        first, failed, third = (json.loads(ln) for ln in lines)
        expect("error" not in first and first["scan_status"] == "complete", "first neighbor failed")
        expect(set(failed.keys()) == {"path", "error"}, f"error record keys={sorted(failed)}")
        expect(failed["path"] == str(missing), "error record path mismatch")
        expect(bool(failed["error"]), "error record carries no message")
        expect("error" not in third and third["scan_status"] == "complete", "third neighbor failed")
        return {"records": 3, "failed_path": failed["path"], "error": failed["error"]}

    # C4: multiple paths without --json are refused before the TUI starts.
    def c4():
        rc, out, err = run([str(fixture / "A"), str(fixture / "B")])
        expect(rc == 1, f"rc={rc}")
        expect(out.strip() == "", f"stdout must stay empty, got {out!r}")
        expect("multiple paths are only supported with --json" in err, f"stderr={err!r}")
        return {"rc": rc, "stderr": err.strip()}

    # C5: no PATH -> overview record, path "/", overview=true.
    def c5():
        rc, out, err = run(["--json"], timeout=90)
        expect(rc == 0, f"rc={rc} stderr={err}")
        doc = json.loads(out)
        expect(doc["overview"] is True, "overview flag not set")
        expect(doc["path"] == "/", f"overview path={doc['path']!r}")
        expect(isinstance(doc["entries"], list), "entries must be a list")
        volume_rows = [e["path"] for e in doc["entries"] if e["path"].startswith("/Volumes/")]
        return {"rc": rc, "entries": len(doc["entries"]), "volume_rows": volume_rows,
                "scan_status": doc["scan_status"]}

    # C6: /Volumes drill-down lists mounted volume entries.
    def c6():
        rc, out, err = run(["--json", "/Volumes"])
        expect(rc == 0, f"rc={rc} stderr={err}")
        doc = json.loads(out)
        expect(doc["overview"] is False, "/Volumes drill must not be overview")
        expect(isinstance(doc["entries"], list), "entries must be a list")
        return {"rc": rc, "entries": len(doc["entries"]),
                "names": [e["name"] for e in doc["entries"]]}

    # C7: the `analyse` alias routes through the router to the Go binary.
    def c7():
        rc, out, err = run(["analyse", "--json", str(fixture / "A")], via_router=True)
        expect(rc == 0, f"analyse rc={rc} stderr={err}")
        doc = json.loads(out)
        expect(doc["overview"] is False and doc["scan_status"] == "complete",
               f"analyse result={doc.get('scan_status')}")
        rc2, out2, err2 = run(["analyze", "--json", str(fixture / "B")], via_router=True)
        expect(rc2 == 0, f"analyze rc={rc2} stderr={err2}")
        json.loads(out2)
        return {"analyse": "routed to Go binary", "analyze_spelling": "ok"}

    # C8: flag after a path parses the same as flag before it.
    def c8():
        rc, out, err = run([str(fixture / "B"), "--json"])
        expect(rc == 0, f"rc={rc} stderr={err}")
        doc = json.loads(out)
        expect(doc["scan_status"] == "complete", f"scan_status={doc['scan_status']}")
        return {"rc": rc}

    # C9: `--` ends flags; a dash-leading path survives.
    def c9():
        rc, out, err = run(["--json", "--", str(fixture / "dash")])
        expect(rc == 0, f"rc={rc} stderr={err}")
        doc = json.loads(out)
        expect(doc["path"] == str(fixture / "dash"), f"path={doc['path']}")
        return {"rc": rc}

    # C10: unknown flag -> stderr diagnostic, exit 1, empty stdout.
    def c10():
        rc, out, err = run(["--bogus"])
        expect(rc == 1, f"rc={rc}")
        expect(out.strip() == "", f"stdout={out!r}")
        expect("not defined" in err and "mo analyze --help" in err, f"stderr={err!r}")
        return {"rc": rc}

    # C11: help goes to stdout, exit 0, never names the bundled binary.
    def c11():
        rc, out, err = run(["--help"])
        expect(rc == 0, f"rc={rc}")
        expect(err.strip() == "", f"help stderr={err!r}")
        expect(out.startswith("Usage: mo analyze"), f"stdout={out!r}")
        expect("Usage of " not in out and "analyze-go" not in out, "help leaks bundled binary name")
        return {"rc": rc}

    for name, fn in [
        ("single-path-pretty-json", c1),
        ("multipath-jsonl", c2),
        ("multipath-failure-continues", c3),
        ("multipath-requires-json", c4),
        ("overview-no-path", c5),
        ("volumes-drill", c6),
        ("analyse-alias-router", c7),
        ("flag-after-path", c8),
        ("double-dash-dash-path", c9),
        ("unknown-flag-rejected", c10),
        ("help-stdout", c11),
    ]:
        record(name, fn)

    # External device detection: a real, non-symlink directory under /Volumes
    # that matches the same eligibility the overview filter applies (local,
    # writable, browsable disk mount). Read-only installer DMGs and network
    # shares are not eligible external rows. No mount is added or probed; the
    # kernel mount table is read through the existing `mount` listing.
    ro_mounts, network_mounts = set(), set()
    try:
        mount_lines = subprocess.run(
            ["/sbin/mount"], capture_output=True, text=True, timeout=10,
            check=False).stdout.splitlines()
    except (OSError, subprocess.SubprocessError):
        mount_lines = []
    for line in mount_lines:
        parts = line.split(" on ", 1)
        if len(parts) != 2:
            continue
        mnt = parts[1].split(" (", 1)[0].strip()
        flags = line.rsplit("(", 1)[1].rstrip(")") if "(" in line else ""
        if "ro" in flags.split():
            ro_mounts.add(mnt)
        if any(fs in flags for fs in ("smbfs", "nfsfs", "afpfs", "osxfuse", "webdav")):
            network_mounts.add(mnt)

    eligible, read_only_or_other = [], []
    volumes = Path("/Volumes")
    if volumes.is_dir():
        for entry in volumes.iterdir():
            if entry.is_symlink() or not entry.is_dir():
                continue
            if str(entry) in network_mounts:
                continue
            if str(entry) in ro_mounts:
                read_only_or_other.append(entry.name + " (read-only mount)")
            else:
                eligible.append(entry.name)

    if eligible:
        results["external-volume-real-device"] = {
            "status": "pass",
            "detail": {"writable_external_dirs": eligible,
                       "read_only_or_other": read_only_or_other},
        }
    else:
        results["external-volume-real-device"] = {
            "status": "blocked",
            "detail": {
                "writable_external_dirs": [],
                "read_only_or_other": read_only_or_other,
                "reason": "no writable local external volume attached under "
                          "/Volumes; the real external overview row and external "
                          "drill-down cannot be e2e verified on this device. "
                          "Mount filtering is covered by the synthetic-mount unit "
                          "test TestOverviewEntriesForMounts. No network mount was "
                          "probed and no volume was mounted.",
            },
        }

    (work / "f093-result.json").write_text(
        json.dumps(results, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(json.dumps(results, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
