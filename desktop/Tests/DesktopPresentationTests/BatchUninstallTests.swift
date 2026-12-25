import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor @Suite struct BatchUninstallTests {
    private struct Fixture {
        let root: URL
        let home: URL
        let appsRoot: URL
        let trash: URL
    }

    private func makeFixture() throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("batch-uninstall-\(UUID())", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let appsRoot = root.appendingPathComponent("Applications", isDirectory: true)
        let trash = root.appendingPathComponent("trash", isDirectory: true)
        for dir in [home, appsRoot, trash,
                    home.appendingPathComponent("Library/Caches", isDirectory: true),
                    home.appendingPathComponent("Library/Preferences", isDirectory: true),
                    home.appendingPathComponent("Library/Application Support", isDirectory: true)] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return Fixture(root: root, home: home, appsRoot: appsRoot, trash: trash)
    }

    private func makeBackend(
        fixture: Fixture,
        report: AppRemnantAudit.Report,
        running: Bool = false
    ) -> (ProcessBatchUninstallBackend, () -> [String]) {
        var trashed: [String] = []
        let backend = ProcessBatchUninstallBackend(
            home: fixture.home,
            allowedAppRoots: [fixture.appsRoot],
            isRunning: { _ in running },
            trashItem: { url in
                let destination = fixture.trash.appendingPathComponent("\(trashed.count)-\(url.lastPathComponent)")
                try FileManager.default.moveItem(at: url, to: destination)
                trashed.append(url.lastPathComponent)
            }
        )
        return (backend, { trashed })
    }

    private func makeReport(findings: [AppRemnantAudit.Finding]) -> AppRemnantAudit.Report {
        AppRemnantAudit.Report(
            appName: "Demo",
            bundleID: "com.example.demo",
            findings: findings,
            checkedCategories: ["缓存", "偏好设置"],
            incomplete: []
        )
    }

    private func cacheFinding(_ key: String = "com.example.demo") -> AppRemnantAudit.Finding {
        AppRemnantAudit.Finding(
            id: "Library/Caches/\(key)",
            category: "缓存",
            path: "Library/Caches/\(key)",
            confidence: .bundleIDExact,
            isDirectory: true
        )
    }

    private func preferenceFinding(_ key: String = "com.example.demo") -> AppRemnantAudit.Finding {
        AppRemnantAudit.Finding(
            id: "Library/Preferences/\(key).plist",
            category: "偏好设置",
            path: "Library/Preferences/\(key).plist",
            confidence: .bundleIDExact,
            isDirectory: false
        )
    }

    private func makeApp(in fixture: Fixture, name: String, bundleID: String) throws -> InstalledApp {
        let appURL = fixture.appsRoot.appendingPathComponent("\(name).app", isDirectory: true)
        try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true)
        return InstalledApp(name: name, path: appURL.path, bundleID: .value(bundleID))
    }

    private func makeFiles(in fixture: Fixture, _ relativePaths: [String]) throws {
        for relative in relativePaths {
            let url = fixture.home.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("data".utf8).write(to: url)
        }
    }

    @Test func batchUninstallClearDataOnlyKeepsAppAndTrashesSelectedTargets() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let app = try makeApp(in: fixture, name: "Demo", bundleID: "com.example.demo")
        try makeFiles(in: fixture, [
            "Library/Caches/com.example.demo/cache.bin",
            "Library/Preferences/com.example.demo.plist"
        ])
        let report = makeReport(findings: [cacheFinding(), preferenceFinding()])
        let (backend, trashed) = makeBackend(fixture: fixture, report: report)
        let controller = BatchUninstallController(
            apps: [app],
            backend: backend,
            scanner: { _, _ in report }
        )
        controller.setSelected(true, for: app.id)
        controller.setMode(.clearDataOnly, for: app.id)
        _ = await controller.scanRemnants(for: app.id)
        controller.toggleTarget("Library/Caches/com.example.demo", for: app.id)
        controller.toggleTarget("Library/Preferences/com.example.demo.plist", for: app.id)
        controller.setConfirmed(true, for: app.id)

        let plan = controller.plan()
        #expect(plan.canProceed)
        #expect(plan.removeAppCount == 0 && plan.clearDataOnlyCount == 1 && plan.dataTargetCount == 2)
        let results = controller.execute()
        #expect(results[app.id]?.outcome == .clearedData)
        #expect(FileManager.default.fileExists(atPath: app.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent("Library/Caches/com.example.demo/cache.bin").path))
        #expect(!FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent("Library/Preferences/com.example.demo.plist").path))
        #expect(trashed().count == 2)
        #expect(!trashed().contains("Demo.app"))
    }

    @Test func batchUninstallRemovesAppAndDataAndBlocksRunningOrUnconfirmed() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let app = try makeApp(in: fixture, name: "Demo", bundleID: "com.example.demo")
        try makeFiles(in: fixture, ["Library/Caches/com.example.demo/cache.bin"])
        let report = makeReport(findings: [cacheFinding()])

        let (runningBackend, runningTrashed) = makeBackend(fixture: fixture, report: report, running: true)
        let runningController = BatchUninstallController(
            apps: [app], backend: runningBackend, scanner: { _, _ in report }
        )
        runningController.setSelected(true, for: app.id)
        runningController.setMode(.removeAppAndSelectedData, for: app.id)
        _ = await runningController.scanRemnants(for: app.id)
        runningController.toggleTarget("Library/Caches/com.example.demo", for: app.id)
        runningController.setConfirmed(true, for: app.id)
        let runningResult = runningController.execute()
        #expect(runningResult[app.id]?.outcome.title.contains("运行") == true)
        #expect(runningTrashed().isEmpty)
        #expect(FileManager.default.fileExists(atPath: app.path))

        let (backend, trashed) = makeBackend(fixture: fixture, report: report)
        let controller = BatchUninstallController(
            apps: [app], backend: backend, scanner: { _, _ in report }
        )
        controller.setSelected(true, for: app.id)
        controller.setMode(.removeAppAndSelectedData, for: app.id)
        _ = await controller.scanRemnants(for: app.id)
        controller.toggleTarget("Library/Caches/com.example.demo", for: app.id)
        #expect(!controller.plan().canProceed)
        #expect(controller.execute().isEmpty)
        #expect(trashed().isEmpty)

        controller.setConfirmed(true, for: app.id)
        let results = controller.execute()
        #expect(results[app.id]?.outcome == .removedAppAndData)
        #expect(!FileManager.default.fileExists(atPath: app.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent("Library/Caches/com.example.demo/cache.bin").path))
        #expect(trashed().contains("Demo.app"))
        #expect(trashed().contains("com.example.demo"))
    }

    @Test func batchUninstallBlocksSystemPathsSharedTargetsAndUnsafeTargets() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let systemApp = InstalledApp(
            name: "计算器",
            path: "/System/Applications/Calculator.app",
            bundleID: .value("com.apple.calculator")
        )
        let report = makeReport(findings: [cacheFinding()])
        let (backend, trashed) = makeBackend(fixture: fixture, report: report)
        let systemController = BatchUninstallController(
            apps: [systemApp], backend: backend, scanner: { _, _ in report }
        )
        systemController.setSelected(true, for: systemApp.id)
        systemController.setConfirmed(true, for: systemApp.id)
        let systemResult = systemController.execute()
        #expect(systemResult[systemApp.id]?.outcome.title.contains("应用程序目录") == true)
        #expect(trashed().isEmpty)

        let first = try makeApp(in: fixture, name: "First", bundleID: "com.example.shared")
        let second = try makeApp(in: fixture, name: "Second", bundleID: "com.example.shared")
        let sharedFinding = cacheFinding("com.example.shared")
        let sharedReport = makeReport(findings: [sharedFinding])
        let sharedController = BatchUninstallController(
            apps: [first, second], backend: backend, scanner: { _, _ in sharedReport }
        )
        for app in [first, second] {
            sharedController.setSelected(true, for: app.id)
            sharedController.setMode(.clearDataOnly, for: app.id)
            _ = await sharedController.scanRemnants(for: app.id)
            sharedController.toggleTarget(sharedFinding.path, for: app.id)
            sharedController.setConfirmed(true, for: app.id)
        }
        let sharedPlan = sharedController.plan()
        #expect(!sharedPlan.canProceed)
        #expect(sharedPlan.items.contains { $0.issues.contains { $0.message.contains("共享") } })
        #expect(sharedController.execute().isEmpty)
        #expect(trashed().isEmpty)

        let unsafeApp = try makeApp(in: fixture, name: "Unsafe", bundleID: "com.example.unsafe")
        try makeFiles(in: fixture, ["Documents/private.txt"])
        let unsafeReport = makeReport(findings: [
            AppRemnantAudit.Finding(
                id: "Documents/private.txt",
                category: "文档",
                path: "Documents/private.txt",
                confidence: .bundleIDExact,
                isDirectory: false
            )
        ])
        let unsafeController = BatchUninstallController(
            apps: [unsafeApp], backend: backend, scanner: { _, _ in unsafeReport }
        )
        unsafeController.setSelected(true, for: unsafeApp.id)
        unsafeController.setMode(.clearDataOnly, for: unsafeApp.id)
        _ = await unsafeController.scanRemnants(for: unsafeApp.id)
        unsafeController.toggleTarget("Documents/private.txt", for: unsafeApp.id)
        unsafeController.setConfirmed(true, for: unsafeApp.id)
        let unsafeResult = unsafeController.execute()
        #expect(unsafeResult[unsafeApp.id]?.outcome.title.contains("用户数据目录") == true)
        #expect(FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent("Documents/private.txt").path))
        #expect(trashed().isEmpty)

        let outsideCaches = fixture.root.appendingPathComponent("outside-caches", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideCaches, withIntermediateDirectories: true)
        let outsideCache = outsideCaches.appendingPathComponent("com.example.demo")
        try Data("outside".utf8).write(to: outsideCache)
        let cachesDir = fixture.home.appendingPathComponent("Library/Caches")
        try FileManager.default.removeItem(at: cachesDir)
        try FileManager.default.createSymbolicLink(at: cachesDir, withDestinationURL: outsideCaches)
        let symlinkApp = try makeApp(in: fixture, name: "Symlink", bundleID: "com.example.demo")
        let symlinkReport = makeReport(findings: [cacheFinding()])
        let symlinkController = BatchUninstallController(
            apps: [symlinkApp], backend: backend, scanner: { _, _ in symlinkReport }
        )
        symlinkController.setSelected(true, for: symlinkApp.id)
        symlinkController.setMode(.clearDataOnly, for: symlinkApp.id)
        _ = await symlinkController.scanRemnants(for: symlinkApp.id)
        symlinkController.toggleTarget("Library/Caches/com.example.demo", for: symlinkApp.id)
        symlinkController.setConfirmed(true, for: symlinkApp.id)
        let symlinkResult = symlinkController.execute()
        #expect(symlinkResult[symlinkApp.id]?.outcome.title.contains("用户数据目录") == true)
        #expect(FileManager.default.fileExists(atPath: outsideCache.path))
        #expect(trashed().isEmpty)
    }

    @Test func batchUninstallDirectTrashFallbackHandlesRootOwnedAppAndTccContainer() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let userTrash = fixture.home.appendingPathComponent(".Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: userTrash, withIntermediateDirectories: true)
        let app = try makeApp(in: fixture, name: "Protected", bundleID: "com.example.protected")
        let container = fixture.home.appendingPathComponent("Library/Containers/com.example.protected", isDirectory: true)
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        let report = makeReport(findings: [
            AppRemnantAudit.Finding(
                id: "Library/Containers/com.example.protected",
                category: "容器", path: "Library/Containers/com.example.protected",
                confidence: .bundleIDExact, isDirectory: true
            )
        ])
        var trashed: [String] = []
        let backend = ProcessBatchUninstallBackend(
            home: fixture.home,
            allowedAppRoots: [fixture.appsRoot],
            isRunning: { _ in false },
            trashItem: { url in
                if url.path.contains("/Library/Containers/") {
                    throw CocoaError(.fileWriteNoPermission)
                }
                let destination = fixture.trash.appendingPathComponent("\(trashed.count)-\(url.lastPathComponent)")
                try FileManager.default.moveItem(at: url, to: destination)
                trashed.append(url.lastPathComponent)
            },
            finderTrash: { _ in "finder should not be needed" }
        )
        let controller = BatchUninstallController(
            apps: [app], backend: backend, scanner: { _, _ in report }
        )
        controller.setSelected(true, for: app.id)
        controller.setMode(.removeAppAndSelectedData, for: app.id)
        controller.loadCandidates(report, for: app.id)
        controller.toggleTarget("Library/Containers/com.example.protected", for: app.id)
        controller.setConfirmed(true, for: app.id)

        let result = controller.execute()
        #expect(result[app.id]?.outcome == .removedAppAndData)
        #expect(!FileManager.default.fileExists(atPath: app.path))
        #expect(FileManager.default.fileExists(atPath: userTrash.appendingPathComponent("com.example.protected").path))
        #expect(trashed.contains("Protected.app"))
    }

    @Test func batchUninstallFinderFallbackAndFailureReason() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let outsideTrash = fixture.root.appendingPathComponent("outside-trash", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideTrash, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: fixture.home.appendingPathComponent(".Trash", isDirectory: true),
            withDestinationURL: outsideTrash
        )
        let app = try makeApp(in: fixture, name: "FinderFallback", bundleID: "com.example.finder")
        let report = makeReport(findings: [])
        let backend = ProcessBatchUninstallBackend(
            home: fixture.home,
            allowedAppRoots: [fixture.appsRoot],
            isRunning: { _ in false },
            trashItem: { _ in throw CocoaError(.fileWriteNoPermission) },
            finderTrash: { url in
                try? FileManager.default.moveItem(at: url, to: fixture.trash.appendingPathComponent(url.lastPathComponent))
                return nil
            }
        )
        let controller = BatchUninstallController(
            apps: [app], backend: backend, scanner: { _, _ in report }
        )
        controller.setSelected(true, for: app.id)
        controller.setConfirmed(true, for: app.id)
        let result = controller.execute()
        #expect(result[app.id]?.outcome == .removedAppAndData)
        #expect(!FileManager.default.fileExists(atPath: app.path))
        #expect(FileManager.default.fileExists(atPath: fixture.trash.appendingPathComponent("FinderFallback.app").path))

        let second = try makeApp(in: fixture, name: "FinderBlocked", bundleID: "com.example.blocked")
        let blockedBackend = ProcessBatchUninstallBackend(
            home: fixture.home,
            allowedAppRoots: [fixture.appsRoot],
            isRunning: { _ in false },
            trashItem: { _ in throw CocoaError(.fileWriteNoPermission) },
            finderTrash: { _ in "macOS 阻止了自动化控制 Finder；请允许控制 Finder。" }
        )
        let emptyReport = makeReport(findings: [])
        let blocked = BatchUninstallController(
            apps: [second], backend: blockedBackend, scanner: { _, _ in emptyReport }
        )
        blocked.setSelected(true, for: second.id)
        blocked.setConfirmed(true, for: second.id)
        let blockedResult = blocked.execute()
        #expect(blockedResult[second.id]?.outcome.title.contains("未能移到废纸篓") == true)
        #expect(blockedResult[second.id]?.detail?.contains("Finder 回退失败") == true)
        #expect(blockedResult[second.id]?.detail?.contains("Finder") == true)
        #expect(FileManager.default.fileExists(atPath: second.path))
    }

    @Test func batchUninstallPreviewRendersOffscreenWithoutScanningOrTrashing() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let view = BatchUninstallView(apps: [], preview: true)
        let host = NSHostingView(rootView: view.frame(width: 720, height: 480))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 480),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!window.isVisible && !app.isActive)
    }
}
