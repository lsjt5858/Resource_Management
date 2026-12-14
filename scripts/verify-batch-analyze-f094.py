#!/usr/bin/env python3
"""F094 production read-only verification: full / partial / unavailable states,
partial-scan-is-not-empty, and the single-target unavailable contract.

Usage:
    python3 -B scripts/verify-batch-analyze-f094.py <work-dir> [repo-root]

Contract (docs/Mole 功能全览.html F094):
- complete, partial and unavailable are reported as separate states
- a partial scan is not an empty directory: reachable entries and their lower
  bound remain
- a transient/timeout result must not replace a complete cached result
  (covered at Go level: TestScanUnreadableDescendantPreservesCoverageAndGoodCache)
- per-file metering and fast folder estimates differ in shared-block semantics
  (covered at Go level: clone/hardlink dedup tests in the real APFS harness)

This runner only scans isolated fixtures. The locked subtree is chmod-restored
before exit. No cleanup, no Trash move, no privileged call.
"""

import json
import os
import signal
import stat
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
    if not binary.is_file():
        raise SystemExit(f"missing built binary: {binary}")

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

    def run(args, *, timeout=60):
        proc = subprocess.Popen(
            [str(binary), *args],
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

    # Control fixture: a fully readable tree reports complete.
    complete_root = work / "fixtureP" / "complete"
    (complete_root / "sub").mkdir(parents=True, exist_ok=True)
    (complete_root / "a.txt").write_text("alpha", encoding="utf-8")
    (complete_root / "sub" / "n.txt").write_text("nested", encoding="utf-8")

    def p_complete():
        rc, out, err = run(["--json", str(complete_root)])
        expect(rc == 0, f"rc={rc} stderr={err}")
        doc = json.loads(out)
        expect(doc["scan_status"] == "complete", f"scan_status={doc['scan_status']}")
        expect(len(doc["entries"]) >= 1, "complete control listing is empty")
        return {"scan_status": doc["scan_status"], "entries": len(doc["entries"]),
                "total_files": doc["total_files"]}

    # Partial fixture: one readable sibling, one locked subtree.
    partial_root = work / "fixtureP" / "partial"
    child = partial_root / "child"
    locked = child / "locked"
    (locked).mkdir(parents=True, exist_ok=True)
    (child / "readable.bin").write_text("readable-data-pad", encoding="utf-8")
    with open(locked / "hidden.bin", "wb") as fh:
        fh.write(b"\0" * (1 << 20))

    def p_partial_keeps_entries():
        os.chmod(locked, 0o000)
        try:
            rc, out, err = run(["--json", str(partial_root)])
            expect(rc == 0, f"rc={rc} stderr={err}")
            doc = json.loads(out)
            expect(doc["scan_status"] == "partial", f"scan_status={doc['scan_status']}")
            # Partial is not an empty directory: the reachable child row survives.
            expect(len(doc["entries"]) >= 1, "partial scan dropped all entries")
            child_rows = [e for e in doc["entries"] if e["path"] == str(child)]
            expect(len(child_rows) == 1, f"child row missing: {doc['entries']}")
            row = child_rows[0]
            expect(row["scan_status"] == "partial", f"child state={row['scan_status']}")
            # Readable bytes (18) are counted; the locked 1 MiB is not.
            expect(doc["total_files"] >= 1, "partial total_files is 0")
            expect(row["size"] > 0, "partial row carries no readable lower bound")
            hidden_listed = any(e["path"] == str(locked / "hidden.bin") for e in doc["entries"])
            expect(not hidden_listed, "locked subtree leaked into listing")
            return {"scan_status": doc["scan_status"], "entries": len(doc["entries"]),
                    "child_size": row["size"], "total_files": doc["total_files"]}
        finally:
            os.chmod(locked, 0o755)

    # Unavailable: scanning the locked directory directly cannot be opened.
    def p_unavailable_single_target():
        os.chmod(locked, 0o000)
        try:
            rc, out, err = run(["--json", str(locked)])
            expect(rc == 1, f"rc={rc}")
            expect(out.strip() == "", f"unavailable single target wrote stdout: {out!r}")
            expect(err.startswith("failed to scan directory:"), f"stderr={err!r}")
            expect("permission denied" in err, f"stderr={err!r}")
            return {"rc": rc, "stderr": err.strip()}
        finally:
            os.chmod(locked, 0o755)

    for name, fn in [
        ("complete-control", p_complete),
        ("partial-keeps-reachable-entries", p_partial_keeps_entries),
        ("unavailable-single-target", p_unavailable_single_target),
    ]:
        record(name, fn)

    # Go-level evidence is collected by scripts/verify-batch-analyze.sh into
    # f094-unit-tests.log; summarize the contract points here so the report can
    # cross-reference them without re-running the suite.
    results["go-level-reference"] = {
        "status": "reference",
        "detail": {
            "transient-result-does-not-overwrite-good-cache":
                "TestScanUnreadableDescendantPreservesCoverageAndGoodCache",
            "partial-denial-is-cached-while-transient-is-not":
                "same test, denial-only partial persists; transient partial is refused",
            "apfs-clone-shared-blocks-count-once":
                "TestScanPathConcurrentCountsSharedBlockClonesOnce, "
                "TestCountableFileSizeCountsSharedBlockClonesOnce",
            "hardlink-and-clone-together":
                "TestCountableFileSizeDeduplicatesClonesWithHardlinks",
            "du-failure-partial-and-unavailable-decode":
                "TestDuFailureKeepsDiagnosticAndPartialBytes",
        },
    }

    (work / "f094-result.json").write_text(
        json.dumps(results, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(json.dumps(results, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
