#!/usr/bin/env python3
"""Scoped offline verification for F004 permanent path/category exclusions.

Usage:
    python3 -B scripts/verify-f004-exclusions.py /absolute/existing/output-directory [repo-root]

Mirrors scripts/verify-f179-f181-scoped.py and scripts/verify-desktop-readonly.py:
- Retains a new run-* directory under the given output dir; does not clean it.
- Compiles ResourceCore and the two F004-owned ResourceManagement sources with
  swift-frontend, links a small standalone probe with clang. No SwiftPM, no Bats,
  no Go suite, no app Scene launch, no host-directory probe.
- The probe exercises the real production rule model, a real isolated scan, and
  the shared preferences/panel surface. Isolated HOME and TMPDIR keep it off
  daily-use preferences and host data.

Owned sources compiled here:
  desktop/Sources/ResourceCore/CandidateExclusions.swift
  desktop/Sources/ResourceManagement/CandidateExclusionPreferences.swift
  desktop/Sources/ResourceManagement/CandidateExclusionsView.swift

CandidateReview / CandidateScan / Dashboard / Settings / docs are not modified.
"""

import os
import subprocess
import sys
import uuid
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
DEFAULT_REPO = SCRIPT_DIR.parent
PROBE = "f004_exclusions_probe.swift"

PANEL_SOURCES = [
    "CandidateExclusionPreferences.swift",
    "CandidateExclusionsView.swift",
]


def main():
    if len(sys.argv) not in (2, 3):
        raise SystemExit(__doc__)
    output = Path(sys.argv[1]).resolve(strict=True)
    if not output.is_dir() or sys.platform != "darwin":
        raise SystemExit("An existing output directory on macOS is required.")
    repo = Path(sys.argv[2] if len(sys.argv) == 3 else DEFAULT_REPO).resolve()
    if output.is_relative_to(repo):
        raise SystemExit("Keep the retained output outside the repository.")

    branch = subprocess.run(
        ["git", "-C", str(repo), "rev-parse", "--abbrev-ref", "HEAD"],
        capture_output=True, text=True, check=False).stdout.strip() or "unknown"
    head = subprocess.run(
        ["git", "-C", str(repo), "rev-parse", "HEAD"],
        capture_output=True, text=True, check=False).stdout.strip() or "unknown"
    if branch != "lxx":
        raise SystemExit(f"branch gate: expected lxx, got {branch}")

    developer = Path(os.environ.get("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer"))
    sdk = developer / "Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
    toolchain = developer / "Toolchains/XcodeDefault.xctoolchain/usr"
    frontend, linker = toolchain / "bin/swift-frontend", toolchain / "bin/clang"
    if not sdk.is_dir() or not frontend.is_file() or not linker.is_file():
        raise SystemExit("Xcode compiler and SDK not found. Set DEVELOPER_DIR.")

    core_sources = sorted((repo / "desktop/Sources/ResourceCore").glob("*.swift"))
    panel_dir = repo / "desktop/Sources/ResourceManagement"
    panel_sources = [panel_dir / name for name in PANEL_SOURCES]
    probe_src = SCRIPT_DIR / PROBE
    for path in [*core_sources, *panel_sources, probe_src]:
        if not path.is_file():
            raise SystemExit(f"Missing expected source: {path}")

    working = output / ("run-" + uuid.uuid4().hex)
    working.mkdir(mode=0o700)
    (working / "home").mkdir()
    (working / "tmp").mkdir()
    print(f"Retained output: {working}", flush=True)
    print(f"branch={branch} head={head}", flush=True)

    target = "arm64-apple-macosx14.0" if os.uname().machine == "arm64" else "x86_64-apple-macosx14.0"
    base_args = [
        "-target", target, "-swift-version", "6", "-package-name", "ResourceManagement",
        "-sdk", sdk, "-enable-testing",
        "-parse-as-library", "-I", working, "-module-cache-path", working / "ModuleCache",
        "-Xcc", "-fmodules-prune-interval=0",
    ]

    def run(*command, timeout=300):
        subprocess.run([os.fspath(part) for part in command], cwd=working, check=True, timeout=timeout)

    # 1) ResourceCore module + object.
    core = [*base_args, "-module-name", "ResourceCore", *core_sources]
    run(frontend, "-emit-module", *core, "-o", working / "ResourceCore.swiftmodule")
    run(frontend, "-c", *core, "-o", working / "ResourceCore.o")

    # 2) F004 panel subset: preferences + owned view, compiled against ResourceCore.
    panel = [*base_args, "-module-name", "F004Panel", *panel_sources]
    run(frontend, "-emit-module", *panel, "-o", working / "F004Panel.swiftmodule")
    run(frontend, "-c", *panel, "-o", working / "F004Panel.o")

    # 3) Probe object.
    run(frontend, "-c", *base_args, "-module-name", "F004Probe", probe_src,
        "-o", working / "F004Probe.o")

    # 4) Link. System frameworks follow the existing standalone harness precedent.
    executable = working / "verify-f004"
    run(
        linker, "-target", target, "-isysroot", sdk,
        working / "ResourceCore.o", working / "F004Panel.o", working / "F004Probe.o",
        "-framework", "AppKit", "-framework", "DiskArbitration",
        "-L", str(toolchain / "lib/swift/macosx"), "-L/usr/lib/swift",
        "-Wl,-rpath,/usr/lib/swift", "-o", executable,
    )

    env = dict(
        os.environ,
        HOME=str(working / "home"),
        TMPDIR=str(working / "tmp") + "/",
        MOLE_TEST_NO_AUTH="1",
        MO_NO_OPLOG="1",
        RESOURCE_LIVE_LOOKUP="0",
    )
    env.pop("RESOURCE_LIVE_CHECKOUT", None)
    log = working / "run.log"
    result = subprocess.run(
        [str(executable), str(working), branch, head],
        cwd=working, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120,
    )
    log.write_bytes(result.stdout)
    sys.stdout.write(result.stdout.decode("utf-8", errors="replace"))
    if result.returncode != 0:
        raise SystemExit(f"F004 probe failed with status {result.returncode}; log: {log}")
    if not (working / "f004-evidence.json").is_file():
        raise SystemExit(f"Missing evidence file: {working / 'f004-evidence.json'}")
    print(f"PASS F004: evidence retained at {working / 'f004-evidence.json'}")


if __name__ == "__main__":
    main()
