#!/usr/bin/env python3
"""Run an explicitly scoped ResourceCore regression without SwiftPM or cleanup.

Usage: python3 -B scripts/verify-desktop-readonly.py /absolute/existing/output-directory [--build-desktop]
Uses Xcode and retains a new run-* directory with compiler artifacts and fixtures.
With --build-desktop, also links the native app executable and stages its logo bundle.
This is not the full desktop suite and does not launch Mole or the desktop app.
"""

import os
from pathlib import Path
import platform
import plistlib
import shutil
import subprocess
import sys
import uuid


RUNNER = r'''
import Foundation
import ResourceCore

@main struct ReadOnlyVerification {
    static func main() async throws {
        try await checkReadPayloadCancellation()
        print("PASS M1: cancelled JSON decode delivers neither data nor an invalid-JSON error")
        let working = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try checkAppInventoryF180F182(in: working)
        print("PASS F180/F182: inventory decoding and row identity regressions")
        try checkApplicationsDiscoveryRoots(in: working)
        print("PASS F183: discovery roots are limited to applications requests")
        try checkAppInventorySelection()
        print("PASS F019: filter combinations, stable ties, real zero, and unknown-last ordering")
        try checkHealthExplanationRobustnessM1()
        print("PASS F044: invalid deduction, duplicate factor, out-of-range cap and dirty issue are kept out of detail")
        try checkDiskDistributionTimestamps()
        print("PASS F037: exact timestamp and classification consistency across reports")
        try checkDirectoryComparisonCoverage()
        try checkDirectorySession()
        print("PASS F038: comparison coverage and consecutive complete reports")
        try checkBatteryTimeLeft()
        print("PASS F049: valid minutes, preserved row fields, and legacy placeholders")
        try checkNetworkEvidenceStates()
        try checkNetworkPrivacyF055()
        print("PASS F055: list/history evidence states, zero and privacy compatibility")
        try checkStartupStreamOwnership()
        try checkDirectorySelectionPath(in: working)
        print("PASS F185: exact local directory argv, distinct alias spelling and ambiguous path rejection")
        try checkAppStoreBundleContainment(in: working)
        print("PASS F030: pinned bundle directories, symlink rejection, FIFO and bounded plist")
        try await checkStartupDirectoryLimits(in: working)
        print("PASS F028 limits: independent directory quota and explicit partial report")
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
    "DirectorySelectionPathTests", "DirectoryComparisonCoverageTests", "DirectoryComparisonSessionTests",
    "BatteryEvidenceTimeLeftBoundF049Tests", "NetworkEvidenceStatesTests", "StartupDirectoryStreamTests",
    "AppInventoryF180F182Tests", "UninstallDiscoveryRootsF183Tests", "AppInventorySelectionRegressionTests", "ReadPayloadCancellationTests",
    "HealthExplanationRobustnessM1Tests",
    "DiskDistributionTimestampReuseTests", "AppStoreBundleContainmentTests", "StartupDirectoryLimitTests", "NetworkDetailF055Tests",
)


def build_desktop(run, frontend, link, args, repo, working, target, sdk):
    desktop = repo / "desktop/Sources/ResourceManagement"
    logo = desktop / "Resources/ProjectLogo.png"
    name = "ResourceManagement_ResourceManagement.bundle"
    bundle = working / name
    bundle.mkdir()
    with (bundle / "Info.plist").open("xb") as f:
        plistlib.dump({"CFBundleIdentifier": "local.resourcemanagement.resources", "CFBundlePackageType": "BNDL"}, f)
    shutil.copyfile(logo, bundle / logo.name)
    accessor = working / "resource_bundle_accessor.swift"
    with accessor.open("x", encoding="utf-8") as f:
        f.write(f'''import Foundation
extension Bundle {{
    static let module: Bundle = {{
        let url = Bundle.main.bundleURL.appendingPathComponent("{name}")
        guard let resources = Bundle(url: url) else {{
            fatalError("Missing ResourceManagement resource bundle at \\(url.path)")
        }}
        return resources
    }}()
}}
''')
    sources = sorted(desktop.glob("*.swift"))
    raster = desktop.parent / "PlanetRaster"
    raster_object = working / "PlanetRaster.o"
    run(frontend.with_name("clang"), "-target", target, "-isysroot", sdk, "-I", raster / "include",
        "-c", raster / "PlanetRaster.c", "-o", raster_object)
    args = [*args, "-I", raster / "include"]
    app = working / "ResourceManagement"
    run(frontend, "-c", *args, "-module-name", "ResourceManagement", *sources, accessor, "-o", working / "ResourceManagement.o")
    link(app, working / "ResourceManagement.o", raster_object)
    if not os.access(app, os.X_OK):
        raise RuntimeError(f"Missing desktop executable at {app}")
    print(f"Linked desktop (not launched): {app}", flush=True)

    # Reuse the full production module with a renamed entry point; only the
    # presentation assertions run, not the desktop application or its delegate.
    module = [*args, "-module-name", "ResourceManagement", *sources, accessor]
    run(frontend, "-emit-module", *module, "-o", working / "ResourceManagement.swiftmodule")
    test_object = working / "PresentationModule.o"
    run(frontend, "-c", *module, "-entry-point-function-name", "mole_uninvoked_app_main", "-o", test_object)
    test = repo / "desktop/Tests/DesktopPresentationTests/AppsDashboardPageF184Tests.swift"
    runner = working / "PresentationVerification.swift"
    with runner.open("x", encoding="utf-8") as f:
        f.write('''@main struct PresentationVerification {
    @MainActor static func main() throws {
        try checkAppInventoryPresentation()
        print("PASS F184: clear empty, failed, partial and retained app inventory states")
    }
}
''')
    checks = working / "PresentationVerification.o"
    run(frontend, "-c", *args, "-D", "MOLE_MEMORY_CHECK", "-module-name", "PresentationVerification", test, runner, "-o", checks)
    executable = working / "verify-presentation"
    link(executable, test_object, checks, raster_object)
    run(executable, timeout=30)


def main():
    if len(sys.argv) not in (2, 3) or (len(sys.argv) == 3 and sys.argv[2] != "--build-desktop") or not Path(sys.argv[1]).is_absolute():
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
    args = ["-target", target, "-swift-version", "6", "-package-name", "desktop", "-sdk", sdk, "-enable-testing",
            "-parse-as-library", "-I", working, "-module-cache-path", working / "ModuleCache",
            "-Xcc", "-fmodules-prune-interval=0"]
    def run(*command, timeout=None):
        subprocess.run([os.fspath(part) for part in command], cwd=working, check=True, timeout=timeout)

    core = [*args, "-module-name", "ResourceCore", *sources]
    run(frontend, "-emit-module", *core, "-o", working / "ResourceCore.swiftmodule")
    run(frontend, "-c", *core, "-o", working / "ResourceCore.o")
    run(frontend, "-c", *args, "-D", "MOLE_MEMORY_CHECK", "-module-name", "Verification",
        *tests, runner, "-o", working / "Verification.o")
    def link(executable, *objects):
        run(linker, "-target", target, "-isysroot", sdk, working / "ResourceCore.o", *objects,
            "-L" + str(toolchain / "lib/swift/macosx"), "-L/usr/lib/swift", "-Wl,-rpath,/usr/lib/swift", "-o", executable)

    executable = working / "verify"
    link(executable, working / "Verification.o")
    run(executable, working, timeout=30)
    if len(sys.argv) == 3:
        build_desktop(run, frontend, link, args, repo, working, target, sdk)


if __name__ == "__main__":
    main()
