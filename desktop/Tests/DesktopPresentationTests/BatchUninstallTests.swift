import AppKit
import Darwin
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
        let results = await controller.execute()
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
        let runningResult = await runningController.execute()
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
        let emptyResult = await controller.execute()
        #expect(emptyResult.isEmpty)
        #expect(trashed().isEmpty)

        controller.setConfirmed(true, for: app.id)
        let results = await controller.execute()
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
        let systemResult = await systemController.execute()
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
        let sharedEmpty = await sharedController.execute()
        #expect(sharedEmpty.isEmpty)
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
        let unsafeResult = await unsafeController.execute()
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
        let symlinkResult = await symlinkController.execute()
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

        let result = await controller.execute()
        #expect(result[app.id]?.outcome == .removedAppAndData)
        #expect(!FileManager.default.fileExists(atPath: app.path))
        #expect(FileManager.default.fileExists(atPath: userTrash.appendingPathComponent("com.example.protected").path))
        #expect(trashed.contains("Protected.app"))
    }

    @Test func batchUninstallFinderReceivesPathAsOneArgument() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let app = try makeApp(in: fixture, name: #"带 空格的 O'Brien "Demo""#, bundleID: "com.example.argv")
        // 保留生产脚本的参数与 alias 解析，只把 Finder 操作换成脚本内的路径回显。
        let probe = ProcessBatchUninstallBackend.finderTrashScript
            .replacingOccurrences(of: #"tell application "Finder""#, with: "tell me")
            .replacingOccurrences(of: "delete ", with: "return POSIX path of ")
        try #require(!probe.contains("tell application") && !probe.contains("delete "))

        let process = Process()
        let input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-", app.path]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = output
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: Data(probe.utf8))
        try input.fileHandleForWriting.close()
        let result = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "\(result)")
        // AppleScript 可能将 /var 还原为 /private/var；核对实际指向的目录。
        let returnedPath = result.trimmingCharacters(in: .newlines)
        var selected = stat(), received = stat()
        try #require(stat(app.path, &selected) == 0)
        try #require(stat(returnedPath, &received) == 0)
        #expect(selected.st_dev == received.st_dev && selected.st_ino == received.st_ino)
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
        let result = await controller.execute()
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
        let blockedResult = await blocked.execute()
        #expect(blockedResult[second.id]?.outcome.title.contains("未能移到废纸篓") == true)
        #expect(blockedResult[second.id]?.detail?.contains("Finder 回退失败") == true)
        #expect(blockedResult[second.id]?.detail?.contains("Finder") == true)
        #expect(FileManager.default.fileExists(atPath: second.path))
    }

    @Test func batchUninstallPrivilegedFallbackHandlesProtectedApp() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let app = try makeApp(in: fixture, name: "Privileged", bundleID: "com.example.privileged")
        let report = makeReport(findings: [])
        var privilegedCalls = 0
        var finderCalls = 0
        let backend = ProcessBatchUninstallBackend(
            home: fixture.home,
            allowedAppRoots: [fixture.appsRoot],
            isRunning: { _ in false },
            trashItem: { _ in throw CocoaError(.fileWriteNoPermission) },
            finderTrash: { _ in finderCalls += 1; return "should not be called" },
            privilegedTrash: { url in
                privilegedCalls += 1
                do {
                    try FileManager.default.moveItem(
                        at: url, to: fixture.trash.appendingPathComponent(url.lastPathComponent)
                    )
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }
        )
        let controller = BatchUninstallController(
            apps: [app], backend: backend, scanner: { _, _ in report }
        )
        controller.setSelected(true, for: app.id)
        controller.setConfirmed(true, for: app.id)
        let result = await controller.execute()
        #expect(result[app.id]?.outcome == .removedAppAndData)
        #expect(privilegedCalls == 1)
        #expect(finderCalls == 0)
        #expect(!FileManager.default.fileExists(atPath: app.path))
        #expect(FileManager.default.fileExists(atPath: fixture.trash.appendingPathComponent("Privileged.app").path))
    }

    @Test func batchUninstallPrivilegedCancellationReturnsReason() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let app = try makeApp(in: fixture, name: "PrivilegedCancelled", bundleID: "com.example.cancel")
        let report = makeReport(findings: [])
        let backend = ProcessBatchUninstallBackend(
            home: fixture.home,
            allowedAppRoots: [fixture.appsRoot],
            isRunning: { _ in false },
            trashItem: { _ in throw CocoaError(.fileWriteNoPermission) },
            finderTrash: { _ in "Finder should not be used" },
            privilegedTrash: { _ in "已取消管理员授权。" }
        )
        let controller = BatchUninstallController(
            apps: [app], backend: backend, scanner: { _, _ in report }
        )
        controller.setSelected(true, for: app.id)
        controller.setConfirmed(true, for: app.id)
        let result = await controller.execute()
        #expect(result[app.id]?.outcome.title.contains("未能移到废纸篓") == true)
        #expect(result[app.id]?.detail?.contains("管理员授权移动失败") == true)
        #expect(result[app.id]?.detail?.contains("取消") == true)
        #expect(FileManager.default.fileExists(atPath: app.path))
    }

    @Test func batchUninstallRemovesAppWhenSelectedDataFails() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let app = try makeApp(in: fixture, name: "Partial", bundleID: "com.example.partial")
        let container = fixture.home.appendingPathComponent("Library/Containers/com.example.partial", isDirectory: true)
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        let report = makeReport(findings: [
            AppRemnantAudit.Finding(
                id: "Library/Containers/com.example.partial",
                category: "容器", path: "Library/Containers/com.example.partial",
                confidence: .bundleIDExact, isDirectory: true
            )
        ])
        let backend = ProcessBatchUninstallBackend(
            home: fixture.home,
            allowedAppRoots: [fixture.appsRoot],
            isRunning: { _ in false },
            trashItem: { url in
                if url.path.contains("/Library/Containers/") {
                    throw CocoaError(.fileWriteNoPermission)
                }
                try FileManager.default.moveItem(
                    at: url, to: fixture.trash.appendingPathComponent(url.lastPathComponent)
                )
            },
            finderTrash: { _ in "Finder denied" }
        )
        let controller = BatchUninstallController(
            apps: [app], backend: backend, scanner: { _, _ in report }
        )
        controller.setSelected(true, for: app.id)
        controller.setMode(.removeAppAndSelectedData, for: app.id)
        controller.loadCandidates(report, for: app.id)
        controller.toggleTarget("Library/Containers/com.example.partial", for: app.id)
        controller.setConfirmed(true, for: app.id)

        let result = await controller.execute()
        #expect(result[app.id]?.outcome == .removedAppWithDataFailures(["com.example.partial"]))
        #expect(result[app.id]?.outcome.title == "已卸载应用，部分残留数据未能清理")
        #expect(result[app.id]?.detail == "未清理：com.example.partial")
        #expect(!FileManager.default.fileExists(atPath: app.path))
        #expect(FileManager.default.fileExists(atPath: fixture.trash.appendingPathComponent("Partial.app").path))
        #expect(FileManager.default.fileExists(atPath: container.path))
    }

    @Test func batchUninstallAppFailureLeavesSelectedDataUntouched() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let app = try makeApp(in: fixture, name: "AppBlocked", bundleID: "com.example.appblocked")
        let cache = fixture.home.appendingPathComponent("Library/Caches/com.example.appblocked/cache.bin")
        try FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("data".utf8).write(to: cache)
        let report = makeReport(findings: [cacheFinding("com.example.appblocked")])
        var trashed: [String] = []
        let backend = ProcessBatchUninstallBackend(
            home: fixture.home,
            allowedAppRoots: [fixture.appsRoot],
            isRunning: { _ in false },
            trashItem: { url in
                if url.path.hasSuffix(".app") { throw CocoaError(.fileWriteNoPermission) }
                try FileManager.default.moveItem(
                    at: url, to: fixture.trash.appendingPathComponent(url.lastPathComponent)
                )
                trashed.append(url.lastPathComponent)
            },
            finderTrash: { _ in "Finder denied" }
        )
        let controller = BatchUninstallController(
            apps: [app], backend: backend, scanner: { _, _ in report }
        )
        controller.setSelected(true, for: app.id)
        controller.setMode(.removeAppAndSelectedData, for: app.id)
        controller.loadCandidates(report, for: app.id)
        controller.toggleTarget("Library/Caches/com.example.appblocked", for: app.id)
        controller.setConfirmed(true, for: app.id)

        let result = await controller.execute()
        #expect(result[app.id]?.outcome.title.contains("未能移到废纸篓") == true)
        #expect(trashed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: app.path))
        #expect(FileManager.default.fileExists(atPath: cache.path))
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
