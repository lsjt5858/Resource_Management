#!/usr/bin/env python3
"""F102 路由去重与面板偏好：生产 CLI 只读验收（隔离 HOME/TMPDIR + 隔离 PTY）。

用法:
    python3 scripts/verify-batch-status-f102.py <fresh-output-directory> [built-status-go]

合同 (docs/Mole 功能全览.html, dataset b, F102):
  默认路由走隧道时按该接口统计，避免与物理网卡重复累计；JSON 保留逐接口速率
  （含路由隧道）；空闲非默认隧道隐藏。K 切换猫形象、C 轮换核心数、Q 退出。

证据边界:
  - 本机默认路由为物理网卡时，隧道去重正例无法用真实后端复现：由 Go 确定性
    夹具（注入计数器 + 模拟 route 输出）锁定，本脚本不声称已连 VPN/隧道。
  - 空闲非默认隧道隐藏同样由夹具锁定；E2E 只校验真实物理路由行保留与 JSON
    逐接口字段形状。
"""
import datetime
import fcntl
import json
import os
from pathlib import Path
import pty
import select
import shutil
import signal
import struct
import subprocess
import sys
import termios
import time

ROOT = Path(__file__).resolve().parents[1]
TUNNEL_PREFIXES = ("utun", "tun", "ipsec", "ppp")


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
        TERM="xterm-256color",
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


def real_default_route() -> str:
    p = subprocess.run(["route", "-n", "get", "default"], capture_output=True,
                       text=True, timeout=3, env=dict(os.environ, LC_ALL="C"))
    if p.returncode != 0:
        return ""
    for line in p.stdout.splitlines():
        line = line.strip()
        if ":" not in line:
            continue
        key, value = line.split(":", 1)
        if key.strip() == "interface":
            return value.strip()
    return ""


def source_audit() -> dict:
    checks = {}
    net = (ROOT / "cmd" / "status" / "metrics_network.go").read_text(encoding="utf-8")
    checks["networkTotals_two_pass"] = "for _, n := range stats" in net and net.count("defaultTunnel") >= 2
    checks["defaultRouteInterface_parser"] = "func defaultRouteInterface() string" in net
    main = (ROOT / "cmd" / "status" / "main.go").read_text(encoding="utf-8")
    checks["key:k_cat_toggle"] = 'case "k":' in main
    checks["key:c_cores_cycle"] = 'case "c":' in main
    checks["key:q_quit"] = '"q"' in main and "tea.Quit" in main
    return checks


def pty_prefs_smoke(env: dict, binary: Path) -> dict:
    """隔离 PTY：C 轮换核心数、K 隐藏猫、Q 退出；偏好写入隔离 HOME。"""
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 80, 0, 0))
    proc = subprocess.Popen(
        [str(binary)], stdin=slave, stdout=slave, stderr=slave,
        env=env, cwd=ROOT,
    )
    os.close(slave)
    buf = b""
    try:
        deadline = time.monotonic() + 4
        while time.monotonic() < deadline and len(buf) < 120:
            if select.select([master], [], [], 0.2)[0]:
                try:
                    buf += os.read(master, 65536)
                except OSError:
                    break
        time.sleep(0.5)
        os.write(master, b"c")
        time.sleep(0.4)
        os.write(master, b"k")
        time.sleep(0.4)
        os.write(master, b"q")
        try:
            rc = proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            os.killpg(proc.pid, signal.SIGTERM)
            proc.wait(timeout=5)
            return {"exit": "timeout", "prefs": None, "painted_bytes": len(buf)}
        prefs_path = Path(env["HOME"]) / ".config" / "mole" / "status_prefs"
        prefs = {}
        if prefs_path.exists():
            for line in prefs_path.read_text(encoding="utf-8").splitlines():
                if "=" in line:
                    k, v = line.split("=", 1)
                    prefs[k.strip()] = v.strip()
        return {"exit": rc, "painted_bytes": len(buf), "prefs": prefs}
    finally:
        if proc.poll() is None:
            os.killpg(proc.pid, signal.SIGKILL)
            proc.wait(timeout=5)
        os.close(master)


def main():
    out = Path(sys.argv[1]).resolve()
    binary = Path(sys.argv[2]).resolve(strict=True) if len(sys.argv) > 2 else (ROOT / "bin" / "status-go")
    out.mkdir(mode=0o700, parents=True, exist_ok=True)
    env = setup(out, binary)
    results: dict = {}
    failures: list[str] = []

    route = real_default_route()
    results["real_default_route"] = {"interface": route or None, "is_tunnel": route.startswith(TUNNEL_PREFIXES)}

    p = run([str(out / "mole"), "status", "--json"], env)
    if p.returncode != 0:
        results["snapshot"] = {"exit": p.returncode, "stderr": p.stderr.decode(errors="replace")[:200]}
        failures.append(f"status --json exit={p.returncode}")
        rows = []
    else:
        snap = json.loads(p.stdout)
        rows = snap.get("network") or []
        results["snapshot"] = {
            "exit": 0,
            "network_rows": [
                {"name": r.get("name"), "rx": r.get("rx_rate_mbs"), "tx": r.get("tx_rate_mbs")}
                # IP 属局域网信息，不回显
                for r in rows
            ],
        }
        for r in rows:
            for field in ("name", "rx_rate_mbs", "tx_rate_mbs", "ip"):
                if field not in r:
                    failures.append(f"network row missing {field}: {list(r)}")
        if route and not any(r.get("name") == route for r in rows):
            failures.append(f"routed interface {route} absent from JSON network rows")

    if route.startswith(TUNNEL_PREFIXES):
        results["tunnel_evidence"] = (
            f"real routed tunnel {route} retained in JSON rows; totals use tunnel rates."
        )
    else:
        results["tunnel_evidence"] = (
            "no real tunnel/VPN on this machine (default route is physical); "
            "tunnel-vs-carrier de-duplication and idle non-default tunnel hiding are "
            "covered only by Go fixtures, not by a live tunnel."
        )

    results["source_audit"] = source_audit()
    for key, ok in results["source_audit"].items():
        if not ok:
            failures.append(f"source audit: {key} not found")

    integration = run_go_integration("TestBatchF102")
    results["integration"] = integration
    if integration["exit"] != 0:
        failures.append("F102 subprocess integration tests failed")

    smoke = pty_prefs_smoke(env, binary)
    results["pty_prefs_smoke"] = smoke
    if smoke.get("exit") != 0:
        failures.append(f"PTY smoke exit={smoke.get('exit')}; Q did not quit cleanly")
    prefs = smoke.get("prefs") or {}
    if "cpu_cores" not in prefs:
        failures.append("C key did not persist cpu_cores in isolated HOME")
    if "cat_hidden" not in prefs:
        failures.append("K key did not persist cat_hidden in isolated HOME")

    results["evidence_boundary"] = (
        "采集+渲染单路径集成: TestBatchF102NetworkCollectorRenderDedup 经生产 collector 注入"
        "载波+路由隧道夹具，再走 renderNetworkCard 出卡片，合计速率只取隧道、两行逐接口速率保留，"
        "证据里标注夹具来源与物理/夹具区分。真实 VPN/隧道未连接；隧道去重与空闲非默认隧道隐藏的"
        "实时后端表现仍仅由夹具覆盖。单元夹具: TestNetworkTotalsPrefersTunnelBeforeCarrier、"
        "TestCollectNetworkDefaultTunnel；偏好往返: TestCatHiddenRoundTrip、"
        "TestSavePrefPreservesOtherKeys 及本脚本 PTY。"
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
