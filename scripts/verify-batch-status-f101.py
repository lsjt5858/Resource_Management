#!/usr/bin/env python3
"""F101 进程快照与僵尸进程归因：生产 CLI 只读验收（隔离 HOME/TMPDIR）。

用法:
    python3 scripts/verify-batch-status-f101.py <fresh-output-directory> [built-status-go]

合同 (docs/Mole 功能全览.html, dataset b, F101):
  输出样本时间、是否沿用旧样本、僵尸计数与有限父进程摘要；无法归因不是零；
  诊断不主动终止进程。

证据边界:
  - 回退 ps aux 缺父元数据、父 PID 缺失等反例由 Go 确定性夹具锁定
    （process_watch_test.go）；本脚本只跑本机真实只读 ps 后端。
"""
import datetime
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
ZOMBIE_PARENT_LIMIT = 3


def setup(out: Path, binary: Path):
    (out / "home").mkdir(mode=0o700)
    (out / "tmp").mkdir(mode=0o700)
    (out / "bin").mkdir(mode=0o700)
    shutil.copy2(ROOT / "mole", out / "mole")
    os.chmod(out / "mole", 0o755)
    (out / "lib").symlink_to(ROOT / "lib", target_is_directory=True)
    (out / "bin" / "status-go").symlink_to(binary)
    return dict(
        PATH="/usr/bin:/bin:/usr/sbin:/sbin",
        HOME=str(out / "home"),
        TMPDIR=str(out / "tmp") + "/",
        MOLE_TEST_NO_AUTH="1",
        MO_NO_OPLOG="1",
        LC_ALL="C",
        TERM="dumb",
        GODEBUG="asyncpreemptoff=1",
    )


def run(cmd, env, timeout=45):
    return subprocess.run(cmd, stdin=subprocess.DEVNULL, capture_output=True,
                          timeout=timeout, env=env, cwd=ROOT)


def run_go_integration(pattern: str) -> dict:
    go_env = dict(os.environ)
    go_env.update({
        "GOTOOLCHAIN": "go1.26.10",
        "CGO_ENABLED": "0",
        "GOMAXPROCS": "2",
        "GODEBUG": "asyncpreemptoff=1",
    })
    proc = subprocess.run(
        ["go", "test", "-p", "1", "-count=1", "-run", pattern, "./cmd/status/"],
        capture_output=True, text=True, cwd=ROOT, env=go_env, timeout=180,
    )
    tail = (proc.stdout + proc.stderr).strip().splitlines()[-6:]
    return {"exit": proc.returncode, "pattern": pattern, "tail": tail}


def source_audit() -> dict:
    banned = ("os.Kill", "syscall.Kill", "SIGKILL", "SIGTERM", "terminate(", ".Kill(")
    hits = []
    for f in sorted((ROOT / "cmd" / "status").glob("*.go")):
        if f.name.endswith("_test.go"):
            continue
        for lineno, line in enumerate(f.read_text(encoding="utf-8").splitlines(), 1):
            for tok in banned:
                if tok in line:
                    hits.append(f"{f.relative_to(ROOT)}:{lineno}: {line.strip()}")
    return {"banned_termination_primitives": hits, "clean": not hits}


def main():
    out = Path(sys.argv[1]).resolve()
    binary = Path(sys.argv[2]).resolve(strict=True) if len(sys.argv) > 2 else (ROOT / "bin" / "status-go")
    out.mkdir(mode=0o700, parents=True, exist_ok=True)
    env = setup(out, binary)
    results: dict = {}
    failures: list[str] = []

    p = run([str(out / "mole"), "status", "--json"], env)
    if p.returncode != 0:
        results["snapshot"] = {"exit": p.returncode, "stderr": p.stderr.decode(errors="replace")[:200]}
        failures.append(f"status --json exit={p.returncode}")
        snap = {}
    else:
        snap = json.loads(p.stdout)
        measured = snap.get("process_collected_at") is not None
        record = {
            "exit": 0,
            "process_sample_measured": measured,
            "process_collected_at": snap.get("process_collected_at"),
            "process_stale": snap.get("process_stale"),
            "zombie_count": snap.get("zombie_count"),
            "zombie_parents_complete": snap.get("zombie_parents_complete"),
            "zombie_parents": [
                {"pid": z.get("pid"), "count": z.get("count")}  # 剥离父进程名
                for z in (snap.get("zombie_parents") or [])
            ],
        }
        results["snapshot"] = record

        if measured:
            # 样本已采集：样本时间可解析，陈旧标记为布尔，僵尸计数为整数。
            try:
                datetime.datetime.fromisoformat(snap["process_collected_at"].replace("Z", "+00:00"))
            except (ValueError, AttributeError):
                failures.append("process_collected_at is not RFC3339")
            if not isinstance(snap.get("process_stale"), bool):
                failures.append("measured sample missing boolean process_stale")
            if not isinstance(snap.get("zombie_count"), int):
                failures.append("measured sample missing integer zombie_count")
            if not isinstance(snap.get("zombie_parents_complete"), bool):
                failures.append("measured sample missing boolean zombie_parents_complete")
            parents = snap.get("zombie_parents") or []
            if len(parents) > ZOMBIE_PARENT_LIMIT:
                failures.append(f"zombie_parents {len(parents)} exceeds limit {ZOMBIE_PARENT_LIMIT}")
            for z in parents:
                if not isinstance(z.get("pid"), int) or not isinstance(z.get("count"), int):
                    failures.append(f"malformed zombie parent: {z}")
        else:
            # 未采集：计数/父级/陈旧标记必须整体省略，不得报成零。
            for key in ("zombie_count", "zombie_parents_complete", "process_stale"):
                if key in snap:
                    failures.append(f"unmeasured sample emitted {key}")

    audit = source_audit()
    results["read-only-audit"] = audit
    if not audit["clean"]:
        failures.append("production status code contains a termination primitive")

    integration = run_go_integration("TestBatchF101")
    results["integration"] = integration
    if integration["exit"] != 0:
        failures.append("F101 subprocess integration tests failed")

    results["evidence_boundary"] = (
        "ps 夹具失败/恢复经子进程集成 TestBatchF101ProcessFailureOmitsSample、"
        "TestBatchF101ProcessRecoveryPublishesZombieSummary、"
        "TestBatchF101StaleReuseThenRecover 走真实 watch 入口与 NDJSON 流："
        "成功样本 → 失败样本（复用旧采集时间、stale=true、携带缓存僵尸摘要不报零）→ 新样本恢复；"
        "未在真机上强行杀掉 ps 后端。"
        "夹具单元测试: TestCollectProcessesMarksFallbackParentAttributionIncomplete、"
        "TestFallbackCountsZombiesWithoutGuessingParents、TestSummarizeZombiesCountsAndRanksKnownParents、"
        "TestSummarizeZombiesKeepsAttributionForEmptyCommParent。"
    )
    results["checked_at"] = datetime.datetime.now(datetime.timezone.utc).isoformat()

    (out / "result.json").write_text(json.dumps(results, indent=2, ensure_ascii=False) + "\n")
    print(json.dumps(results, indent=2, ensure_ascii=False))
    if failures:
        print("FAILURES:", file=sys.stderr)
        for f in failures:
            print(" -", f, file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
