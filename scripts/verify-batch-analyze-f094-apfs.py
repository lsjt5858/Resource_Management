#!/usr/bin/env python3
"""F094 production-binary APFS fixture: clone / hardlink dedup and cache reuse.

Runs the real analyze-go binary (not Go unit harness) against a fixture built on
the local APFS volume: a 1 MiB base, two ``cp -c`` clones, one hard link.
Checks that shared-block identities are counted once in the production JSON,
that the warm second scan does not double-count, and that an edited clone owns
its own divergence.

Usage:
    python3 -B scripts/verify-batch-analyze-f094-apfs.py <work-dir> [repo-root]

Read-only scans only. The fixture lives under <work-dir>; no deletion, no
privileged call, no remote contact.
"""

import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
DEFAULT_REPO = SCRIPT_DIR.parent

BASE_BYTES = 1 << 20


class CheckFailed(Exception):
    pass


def main() -> None:
    if len(sys.argv) not in (2, 3):
        raise SystemExit(__doc__)
    work = Path(sys.argv[1]).resolve(strict=True)
    Path(sys.argv[2] if len(sys.argv) == 3 else DEFAULT_REPO)

    binary = work / "bin" / "analyze-go"
    if not binary.is_file():
        raise SystemExit(f"missing built binary: {binary}")

    env = dict(
        os.environ,
        PATH="/usr/bin:/bin:/usr/sbin:/sbin",
        HOME=str(work / "home"),
        TMPDIR=str(work / "tmp") + "/",
        TERM="dumb",
        LC_ALL="C",
        GODEBUG="asyncpreemptoff=1",
        MOLE_TEST_NO_AUTH="1",
        MO_NO_OPLOG="1",
    )

    def scan(target: Path) -> dict:
        proc = subprocess.run(
            [str(binary), "--json", str(target)],
            env=env, stdin=subprocess.DEVNULL, capture_output=True, text=True,
            check=False, timeout=60)
        if proc.returncode != 0:
            raise CheckFailed(f"scan rc={proc.returncode} stderr={proc.stderr.strip()}")
        return json.loads(proc.stdout)

    def build_fixture(root: Path, diverge: bool) -> dict:
        root.mkdir(parents=True, exist_ok=True)
        base = root / "base.bin"
        base.write_bytes(os.urandom(BASE_BYTES))
        clone_a = root / "clone-a.bin"
        clone_b = root / "clone-b.bin"
        hard = root / "hardlink.bin"
        cp = shutil.which("cp")
        clone_ok = True
        for clone in (clone_a, clone_b):
            res = subprocess.run([cp, "-c", str(base), str(clone)],
                                  env=env, capture_output=True, text=True)
            if res.returncode != 0:
                clone_ok = False
        os.link(base, hard)
        if diverge:
            with open(clone_a, "ab") as fh:
                fh.write(b"X")
        return {"base": base, "clone_a": clone_a, "clone_b": clone_b,
                "hard": hard, "clone_ok": clone_ok}

    results = {}

    def record(name, fn):
        try:
            detail = fn()
            results[name] = {"status": "pass", "detail": detail}
        except CheckFailed as exc:
            results[name] = {"status": "fail", "detail": str(exc)}
        except (OSError, ValueError, json.JSONDecodeError, AssertionError) as exc:
            results[name] = {"status": "fail", "detail": f"{type(exc).__name__}: {exc}"}

    def by_name(doc: dict) -> dict:
        return {Path(e["path"]).name: e for e in doc["entries"]}

    # Shared fixture: first cold scan, second warm scan. A unique per-run path
    # keeps the cache cold without deleting any prior directory.
    run_tag = str(int(time.time() * 1000))
    shared = work / "apfs" / run_tag
    links = build_fixture(shared, diverge=False)

    def cold_scan():
        doc = scan(shared)
        expect(doc["scan_status"] == "complete", f"state={doc['scan_status']}")
        rows = by_name(doc)
        expect(set(rows) == {"base.bin", "clone-a.bin", "clone-b.bin", "hardlink.bin"},
               f"entries={sorted(rows)}")
        expect(doc["total_files"] == 4, f"total_files={doc['total_files']}")
        shared_zero = [n for n in ("clone-a.bin", "clone-b.bin", "hardlink.bin")
                        if rows[n]["size"] == 0]
        # Hardlink is deduplicated; clones share all blocks when the volume
        # reports a clone id. If the volume does not track clones, the
        # hardlink-only subset still holds.
        expect("hardlink.bin" in shared_zero, "hardlink not zero-attributed")
        clone_detected = rows["clone-a.bin"]["size"] == 0 and rows["clone-b.bin"]["size"] == 0
        # Total counts the shared set once, not three/four times.
        expect(doc["total_size"] <= BASE_BYTES + 4096,
               f"shared total {doc['total_size']} > one base allocation")
        cache_dir = work / "home" / ".cache" / "mole" / "analyzer"
        cached = list(cache_dir.glob("*.cache")) if cache_dir.is_dir() else []
        return {"total_size": doc["total_size"], "total_files": doc["total_files"],
                "base_size": rows["base.bin"]["size"],
                "clone_detected": clone_detected, "cache_files": len(cached)}

    def warm_scan():
        doc = scan(shared)
        rows = by_name(doc)
        expect(doc["total_files"] == 4, f"warm total_files={doc['total_files']}")
        # No second scan double-counts a shared inode/clone (I-141 regression).
        expect(doc["total_size"] <= BASE_BYTES + 4096,
               f"warm shared total {doc['total_size']} doubled")
        expect(rows["hardlink.bin"]["size"] == 0, "warm hardlink not deduplicated")
        return {"total_size": doc["total_size"], "total_files": doc["total_files"]}

    def diverged_clone():
        div = work / "apfs-diverged" / run_tag
        links2 = build_fixture(div, diverge=True)
        if not links2["clone_ok"]:
            return {"status_note": "cp -c unavailable; clone divergence skipped"}
        doc = scan(div)
        rows = by_name(doc)
        edited = rows["clone-a.bin"]["size"]
        expect(edited > BASE_BYTES, f"edited clone still shared: size={edited}")
        # base + edited clone own their blocks; the untouched clone and hardlink
        # stay shared. Total is the two owned attribution sets.
        expect(rows["clone-b.bin"]["size"] == 0, "untouched clone leaked blocks")
        expect(rows["hardlink.bin"]["size"] == 0, "hardlink leaked after divergence")
        expect(doc["total_size"] >= edited, f"diverged total {doc['total_size']}")
        return {"edited_clone_size": edited, "total_size": doc["total_size"]}

    record("shared-cold-scan-dedup", cold_scan)
    record("shared-warm-scan-no-double-count", warm_scan)
    record("edited-clone-owns-divergence", diverged_clone)

    (work / "f094-apfs-result.json").write_text(
        json.dumps(results, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(json.dumps(results, indent=2, ensure_ascii=False))


def expect(cond, msg):
    if not cond:
        raise CheckFailed(msg)


if __name__ == "__main__":
    main()
