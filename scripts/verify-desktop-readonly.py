#!/usr/bin/env python3
"""Run an explicitly scoped ResourceCore regression without SwiftPM or cleanup.

Usage: python3 -B scripts/verify-desktop-readonly.py /absolute/existing/output-directory
Uses Xcode and retains a new run-* directory with the compiler artifacts and fixtures.
This is not the full desktop suite and does not launch Mole or the desktop app.
"""

import os
from pathlib import Path
import platform
import subprocess
import sys
import uuid


RUNNER = r'''
import Foundation
import ResourceCore

@main struct ReadOnlyVerification {
    static func main() async throws {
        try checkDiskDistributionTimestamps()
        print("PASS F037: exact timestamp and classification consistency across reports")
        try checkDirectoryComparisonCoverage()
        try checkDirectorySession()
        print("PASS F038: comparison coverage and consecutive complete reports")
        try checkBatteryTimeLeft()
        print("PASS F049: valid minutes, preserved row fields, and legacy placeholders")
        try checkNetworkEvidenceStates()
        print("PASS F055: list/history evidence states, zero and privacy compatibility")
        try checkStartupStreamOwnership()
        let working = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let app = working.appendingPathComponent("Fixture.app", isDirectory: true)
        let library = app.appendingPathComponent("Contents/Library", isDirectory: true)
        for kind in ["LaunchAgents", "LaunchDaemons"] {
            let folder = library.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(
                fromPropertyList: ["Label": "example.fixture." + kind], format: .binary, options: 0)
            try data.write(to: folder.appendingPathComponent("item.plist"), options: .withoutOverwriting)
        }
        let info = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "example.fixture"], format: .binary, options: 0)
        try info.write(to: app.appendingPathComponent("Contents/Info.plist"), options: .withoutOverwriting)
        for _ in 0..<10 {
            let report = try await StartupBundleInventory.scan(appURL: app)
            guard report.complete, report.helpers.count == 2, report.appBundleID == "example.fixture" else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        print("PASS F028: borrowed descriptor ownership and ten read-only fixture scans")
    }
}
'''

TESTS = (
    "DirectoryComparisonCoverageTests", "DirectoryComparisonSessionTests",
    "BatteryEvidenceTimeLeftBoundF049Tests", "NetworkEvidenceStatesTests", "StartupDirectoryStreamTests",
    "DiskDistributionTimestampReuseTests",
)


def main():
    if len(sys.argv) != 2 or not Path(sys.argv[1]).is_absolute():
        raise SystemExit(__doc__)
    output = Path(sys.argv[1]).resolve(strict=True)
    if not output.is_dir() or sys.platform != "darwin" or platform.machine() not in ("arm64", "x86_64"):
        raise SystemExit("An existing output directory and native macOS Xcode are required.")
    repo = Path(__file__).resolve().parents[1]
    if output.is_relative_to(repo):
        raise SystemExit("Keep the retained output outside the repository.")
    developer = Path(os.environ.get("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer"))
    sdk = developer / "Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
    toolchain = developer / "Toolchains/XcodeDefault.xctoolchain/usr"
    frontend, linker = toolchain / "bin/swift-frontend", toolchain / "bin/clang"
    if not (sdk.is_dir() and frontend.is_file() and linker.is_file()):
        raise SystemExit("Xcode compiler and SDK not found. Set DEVELOPER_DIR to Xcode's Developer directory.")
    sources = sorted((repo / "desktop/Sources/ResourceCore").glob("*.swift"))
    tests = [repo / f"desktop/Tests/ResourceCoreTests/{name}.swift" for name in TESTS]
    if not sources or not all(path.is_file() for path in tests):
        raise SystemExit("The expected scoped sources or tests are missing.")
    working = output / ("run-" + uuid.uuid4().hex)
    working.mkdir(mode=0o700)
    print(f"Retained output: {working}", flush=True)
    runner = working / "ReadOnlyVerification.swift"
    with runner.open("x", encoding="utf-8") as f:
        f.write(RUNNER)
    target = platform.machine() + "-apple-macosx14.0"
    args = ["-target", target, "-swift-version", "6", "-sdk", sdk, "-enable-testing",
            "-parse-as-library", "-I", working, "-module-cache-path", working / "ModuleCache",
            "-Xcc", "-fmodules-prune-interval=0"]
    def run(*command, timeout=None):
        subprocess.run([os.fspath(part) for part in command], cwd=working, check=True, timeout=timeout)

    core = [*args, "-module-name", "ResourceCore", *sources]
    run(frontend, "-emit-module", *core, "-o", working / "ResourceCore.swiftmodule")
    run(frontend, "-c", *core, "-o", working / "ResourceCore.o")
    run(frontend, "-c", *args, "-D", "MOLE_MEMORY_CHECK", "-module-name", "Verification",
        *tests, runner, "-o", working / "Verification.o")
    executable = working / "verify"
    run(linker, "-target", target, "-isysroot", sdk, working / "ResourceCore.o", working / "Verification.o",
        "-L" + str(toolchain / "lib/swift/macosx"), "-L/usr/lib/swift", "-Wl,-rpath,/usr/lib/swift", "-o", executable)
    run(executable, working, timeout=30)


if __name__ == "__main__":
    main()
