#!/usr/bin/env python3
"""Scoped offline check for F179 partial-size phrasing and F181 external access.

Usage:
    python3 -B scripts/verify-f179-f181-scoped.py /absolute/existing/output-directory [repo-root]

Mirrors scripts/verify-desktop-readonly.py conventions:
- Retains a new run-* directory under the given output dir; does not clean it.
- Compiles ResourceCore with swift-frontend, links a small plain-import consumer
  with clang. No SwiftPM, no Bats, no Go suite, no app launch, no host probes.
- F181: external consumer (`scripts/f181_external_consumer.swift`) uses a plain
  `import ResourceCore` (not @testable), explicitly types DirectoryGrowth /
  ChildChange / Result, calls compare and DirectoryComparisonSession.accept,
  and asserts comparison outcomes.
- F179: compiles DashboardTheme.swift together with the independent test file
  in a standalone module (`-DF179_STANDALONE=1`, no @testable RM import), links
  against ResourceCore, runs `checkF179PartialSizeDescription()` and reports its
  stdout. DashboardDiskPage.swift is parse-checked only; full ResourceManagement
  typecheck belongs to the unified runner.
"""

import os
import subprocess
import sys
import uuid
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
DEFAULT_REPO = SCRIPT_DIR.parent
F181_CONSUMER = "f181_external_consumer.swift"


def main():
    if len(sys.argv) not in (2, 3):
        raise SystemExit(__doc__)
    output = Path(sys.argv[1]).resolve(strict=True)
    repo = Path(sys.argv[2] if len(sys.argv) == 3 else DEFAULT_REPO)
    developer = Path(os.environ.get("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer"))
    sdk = developer / "Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
    toolchain = developer / "Toolchains/XcodeDefault.xctoolchain/usr"
    frontend, linker = toolchain / "bin/swift-frontend", toolchain / "bin/clang"
    if not sdk.is_dir() or not frontend.is_file() or not linker.is_file():
        raise SystemExit("Xcode compiler and SDK not found. Set DEVELOPER_DIR.")

    working = output / ("run-" + uuid.uuid4().hex)
    working.mkdir(mode=0o700)
    print(f"Retained output: {working}", flush=True)

    target = "arm64-apple-macosx14.0"
    core_sources = sorted((repo / "desktop/Sources/ResourceCore").glob("*.swift"))
    f179_theme = repo / "desktop/Sources/ResourceManagement/DashboardTheme.swift"
    f179_page = repo / "desktop/Sources/ResourceManagement/DashboardDiskPage.swift"
    f179_test = repo / "desktop/Tests/DesktopPresentationTests/DashboardPartialSizeDescriptionF179Tests.swift"
    probe_src = SCRIPT_DIR / F181_CONSUMER
    for path in [*core_sources, f179_theme, f179_page, f179_test, probe_src]:
        if not path.is_file():
            raise SystemExit(f"Missing expected source: {path}")

    base_args = [
        "-target", target, "-swift-version", "6", "-sdk", sdk,
        "-parse-as-library", "-I", working, "-module-cache-path", working / "ModuleCache",
    ]

    def run(*command, timeout=300):
        subprocess.run([os.fspath(part) for part in command], cwd=working, check=True, timeout=timeout)

    # 1) ResourceCore module + object (no -enable-testing: external plain import).
    core = [*base_args, "-module-name", "ResourceCore", *core_sources]
    run(frontend, "-emit-module", *core, "-o", working / "ResourceCore.swiftmodule")
    run(frontend, "-c", *core, "-o", working / "ResourceCore.o")

    # 2) F181 external consumer: plain import, explicit types, comparison assertions.
    consumer = working / F181_CONSUMER
    consumer.write_bytes(probe_src.read_bytes())
    run(frontend, "-c", *base_args, "-module-name", "ExternalProbe",
        consumer, "-o", working / "ExternalProbe.o")
    run(linker, "-target", target, "-isysroot", sdk, working / "ResourceCore.o",
        working / "ExternalProbe.o",
        "-L", str(toolchain / "lib/swift/macosx"), "-L/usr/lib/swift",
        "-Wl,-rpath,/usr/lib/swift", "-o", working / "ExternalProbe")
    completed = subprocess.run([str(working / "ExternalProbe")], cwd=working, check=True, timeout=30)
    if completed.returncode != 0:
        raise SystemExit("F181 external probe failed")
    print("PASS F181: non-@testable external consumer compiled, linked and asserted comparison results")

    # 3) F179 standalone runner: DashboardTheme.swift + test file in one module,
    # F179_STANDALONE drops @testable imports and the Testing suite. The runner
    # executes checkF179PartialSizeDescription() and prints its own PASS line.
    f179_args = [*base_args, "-D", "F179_STANDALONE", "-module-name", "F179Runner"]
    run(frontend, "-c", *f179_args, f179_theme, f179_test, "-o", working / "F179Runner.o")
    run(linker, "-target", target, "-isysroot", sdk, working / "ResourceCore.o",
        working / "F179Runner.o",
        "-L", str(toolchain / "lib/swift/macosx"), "-L/usr/lib/swift",
        "-Wl,-rpath,/usr/lib/swift", "-o", working / "F179Runner")
    f179 = subprocess.run([str(working / "F179Runner")], cwd=working, check=True,
                          timeout=30, capture_output=True, text=True)
    if f179.returncode != 0:
        raise SystemExit("F179 standalone runner failed: " + f179.stderr)
    print("F179 runner stdout: " + (f179.stdout.strip() or "(empty)"))

    # DashboardDiskPage.swift parse-only syntax check (page-level private helper
    # is not reachable from the standalone module).
    run(frontend, "-parse-as-library", "-target", target, "-swift-version", "6",
        "-sdk", sdk, "-dump-parse", f179_page)
    print("PASS F179: standalone format assertions executed; DashboardDiskPage parse clean")


if __name__ == "__main__":
    main()
