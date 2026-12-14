#!/usr/bin/env python3
"""F100 持续高 CPU 告警：生产 CLI 只读验收（隔离 HOME/TMPDIR，不弹授权、不写日用）。

用法:
    python3 scripts/verify-batch-status-f100.py <fresh-output-directory> [built-status-go]

合同 (docs/Mole 功能全览.html, dataset b, F100):
  --proc-cpu-alerts 启停；--proc-cpu-threshold 阈值；--proc-cpu-window 持续时长；
  告警只读数，不终止进程。

证据边界:
  - 连续窗口触发的正例由 Go 受控时钟单测锁定（process_watch_test.go），本脚本不
    等待真实 5 分钟窗口，也不构造压测进程。
  - 本机未连接 VPN/后台守护；本脚本只跑本机真实只读后端。
"""
import datetime
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]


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
    return subprocess.run(
        cmd, stdin=subprocess.DEVNULL, capture_output=True,
        timeout=timeout, env=env, cwd=ROOT,
    )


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


def redact(snap: dict) -> dict:
    """只保留合同相关字段，剥离主机名/进程名等可识别信息。"""
    keep = {"process_watch", "process_alerts"}
    out = {k: snap.get(k) for k in keep}
    alerts = out.get("process_alerts") or []
    slim = []
    for a in alerts:
        slim.append({
            "status": a.get("status"),
            "threshold": a.get("threshold"),
            "window": a.get("window"),
            "cpu": a.get("cpu"),
        })
    out["process_alerts"] = slim
    return out


def validate_core(snap: dict) -> bool:
    return bool(snap.get("collected_at")) and (
        (snap.get("cpu") or {}).get("logical_cpu", 0) > 0
        or (snap.get("memory") or {}).get("total", 0) > 0
    )


def source_audit() -> dict:
    """只读静态审计：生产代码（非 *_test.go）不得出现终止进程的原语。"""
    banned = ("os.Kill", "syscall.Kill", "SIGKILL", "SIGTERM", "terminate(", ".Kill(")
    hits = []
    status_dir = ROOT / "cmd" / "status"
    for f in sorted(status_dir.glob("*.go")):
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

    # 正例 1: 默认配置进入快照（enabled=true, threshold=100, window=5m0s）。
    p = run([str(out / "mole"), "status", "--json"], env)
    if p.returncode != 0:
        failures.append(f"default --json exit={p.returncode}: {p.stderr.decode(errors='replace')[:200]}")
        results["default"] = {"exit": p.returncode}
    else:
        snap = json.loads(p.stdout)
        if not validate_core(snap):
            failures.append("default snapshot lacks core metrics")
        cfg = snap.get("process_watch") or {}
        results["default"] = {
            "exit": 0,
            "process_watch": cfg,
            "active_alerts": len(snap.get("process_alerts") or []),
        }
        if cfg.get("enabled") is not True:
            failures.append(f"default process_watch.enabled = {cfg.get('enabled')!r}, want true")
        if cfg.get("cpu_threshold") != 100:
            failures.append(f"default cpu_threshold = {cfg.get('cpu_threshold')!r}, want 100")
        if cfg.get("window") != "5m0s":
            failures.append(f"default window = {cfg.get('window')!r}, want 5m0s")

    # 正例 2: --proc-cpu-alerts=false 关闭告警，不发布 active 告警。
    p = run([str(out / "mole"), "status", "--json", "--proc-cpu-alerts=false"], env)
    if p.returncode != 0:
        failures.append(f"alerts-off exit={p.returncode}: {p.stderr.decode(errors='replace')[:200]}")
    else:
        snap = json.loads(p.stdout)
        cfg = snap.get("process_watch") or {}
        active = [a for a in (snap.get("process_alerts") or []) if a.get("status") == "active"]
        results["alerts-off"] = {"exit": 0, "process_watch": cfg, "active_alerts": len(active)}
        if cfg.get("enabled") is not False:
            failures.append(f"alerts-off enabled = {cfg.get('enabled')!r}, want false")
        if active:
            failures.append(f"alerts-off published {len(active)} active alert(s)")

    # 正例 3: 自定义阈值与时长进入配置（不改默认值，仅本次调用生效）。
    p = run([str(out / "mole"), "status", "--json",
             "--proc-cpu-threshold", "80", "--proc-cpu-window", "2m"], env)
    if p.returncode != 0:
        failures.append(f"custom exit={p.returncode}: {p.stderr.decode(errors='replace')[:200]}")
    else:
        snap = json.loads(p.stdout)
        cfg = snap.get("process_watch") or {}
        results["custom"] = {"exit": 0, "process_watch": cfg}
        if cfg.get("cpu_threshold") != 80:
            failures.append(f"custom threshold = {cfg.get('cpu_threshold')!r}, want 80")
        if cfg.get("window") != "2m0s":
            failures.append(f"custom window = {cfg.get('window')!r}, want 2m0s")

    # Invalid thresholds must fail at flag validation, not at JSON encoding.
    for label, value in (("negative-threshold", "-1"), ("nan-threshold", "NaN"),
                         ("infinite-threshold", "+Inf")):
        p = run([str(out / "mole"), "status", "--json", f"--proc-cpu-threshold={value}"], env)
        reason = b"--proc-cpu-threshold must be >= 0" in p.stderr
        results[f"reject:{label}"] = {
            "exit": p.returncode,
            "stdout_empty": len(p.stdout) == 0,
            "stderr_mentions_flag": reason,
        }
        if p.returncode == 0 or p.stdout or not reason:
            failures.append(f"{label} did not fail at flag validation")

    # 反例 2: 零时长窗口被拒绝。
    p = run([str(out / "mole"), "status", "--json", "--proc-cpu-window=0s"], env)
    results["reject:zero-window"] = {
        "exit": p.returncode,
        "stdout_empty": len(p.stdout) == 0,
        "stderr_mentions_flag": b"proc-cpu-window" in p.stderr,
    }
    if p.returncode == 0 or p.stdout:
        failures.append("zero window accepted or emitted JSON")

    audit = source_audit()
    results["read-only-audit"] = audit
    if not audit["clean"]:
        failures.append("production status code contains a termination primitive")

    integration = run_go_integration("TestBatchF100")
    results["integration"] = integration
    if integration["exit"] != 0:
        failures.append("F100 subprocess integration tests failed")

    results["evidence_boundary"] = (
        "窗口持续触发与复位经子进程集成 TestBatchF100WatchAlertThroughProductionStream 走真实 "
        "watch 入口与 NDJSON 流：受控样本打在进程采集接缝，短显式窗口 40ms；首次越过阈值的样本"
        "不立刻告警，持续超窗后才 active，回落后清除。未用真实压测进程、"
        "未等待真实 5 分钟、未连接 VPN。受控时钟单元测试: TestProcessWatcherTriggersAfterContinuousWindow、"
        "TestProcessWatcherResetsWhenUsageDrops、TestProcessWatcherResetsOnPIDReuse。"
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
