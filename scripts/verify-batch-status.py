#!/usr/bin/env python3
"""F100/F101/F102 批次验收聚合器：依次运行三个独立验收脚本，汇总脱敏证据。

用法:
    python3 scripts/verify-batch-status.py <fresh-review-dir> <isolated-status-go>

先在仓库外单独构建后端。本聚合器拒收仓库里的二进制，不替换任何后端；每个子脚本
使用各自的隔离 HOME/TMPDIR/PTY，不安装、不提权、不执行清理、不写操作日志。
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = {
    "F100": "scripts/verify-batch-status-f100.py",
    "F101": "scripts/verify-batch-status-f101.py",
    "F102": "scripts/verify-batch-status-f102.py",
}


def main():
    if len(sys.argv) != 3:
        raise SystemExit("usage: verify-batch-status.py <fresh-review-dir> <isolated-status-go>")
    review = Path(sys.argv[1]).resolve()
    binary = Path(sys.argv[2]).resolve(strict=True)
    if ROOT in binary.parents or not binary.is_file() or not os.access(binary, os.X_OK):
        raise SystemExit("status-go must be a separate executable built outside the checkout")
    review.mkdir(mode=0o700)
    summary = {}
    overall_ok = True

    for fid, rel in SCRIPTS.items():
        staging = Path(tempfile.mkdtemp(prefix=f"mole-{fid.lower()}-", dir=os.environ.get("TMPDIR", "/tmp")))
        try:
            proc = subprocess.run(
                [sys.executable, str(ROOT / rel), str(staging), str(binary)],
                capture_output=True, text=True, cwd=ROOT,
            )
            result_file = staging / "result.json"
            evidence_name = f"{fid.lower()}-result.json"
            evidence = None
            if result_file.exists():
                evidence = json.loads(result_file.read_text(encoding="utf-8"))
                shutil.copy2(result_file, review / evidence_name)
            summary[fid] = {
                "exit": proc.returncode,
                "evidence": evidence_name if result_file.exists() else None,
                "stderr": proc.stderr.strip()[:500],
            }
            if proc.returncode != 0:
                overall_ok = False
        finally:
            shutil.rmtree(staging, ignore_errors=True)

    (review / "summary.json").write_text(json.dumps(summary, indent=2, ensure_ascii=False) + "\n")
    print(json.dumps(summary, indent=2, ensure_ascii=False))
    sys.exit(0 if overall_ok else 1)


if __name__ == "__main__":
    main()
