import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceManagement

@MainActor private final class MockAIToolUninstallBackend: AIToolUninstallBackend {
    let homeDirectory: URL
    let allowedAppRoots: [URL]
    var installations: [AIToolInstallation] = []
    var running: Set<AIToolUninstallTool> = []
    var failNames: Set<String> = []
    var trashCalls: [URL] = []

    init(homeDirectory: URL, allowedAppRoots: [URL]) {
        self.homeDirectory = homeDirectory
        self.allowedAppRoots = allowedAppRoots
    }

    func installedTools() -> [AIToolInstallation] {
        installations
    }

    func isRunning(_ tool: AIToolUninstallTool) -> Bool {
        running.contains(tool)
    }

    func trashItem(at url: URL) throws {
        if failNames.contains(url.lastPathComponent) {
            throw CocoaError(.fileWriteNoPermission)
        }
        trashCalls.append(url)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}

@MainActor @Suite struct AIToolUninstallTests {
    private func makeFixture() throws -> (root: URL, home: URL, apps: URL) {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("ai-tool-uninstall-\(UUID())", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let apps = root.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        return (root, home, apps)
    }

    private func makeApp(name: String, apps: URL) throws -> URL {
        let url = apps.appendingPathComponent("\(name).app", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeData(_ relative: String, home: URL) throws -> URL {
        let url = home.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("data".utf8).write(to: url)
        return url
    }

    @Test func aiToolUninstallAppOnlyKeepsData() throws {
        let (root, home, apps) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try makeApp(name: "Claude", apps: apps)
        let data = try makeData("Library/Application Support/Claude/cache.bin", home: home)
        let backend = MockAIToolUninstallBackend(homeDirectory: home, allowedAppRoots: [apps])
        backend.installations = [AIToolInstallation(tool: .claudeDesktop, appPath: app.path)]
        let controller = AIToolUninstallController(backend: backend)
        controller.refresh()
        controller.setConfirmed(true, for: .claudeDesktop)

        let outcome = controller.execute(tool: .claudeDesktop, confirmed: true)
        #expect(outcome == .uninstalled(removedData: false))
        #expect(backend.trashCalls.map(\.path) == [app.path])
        #expect(!FileManager.default.fileExists(atPath: app.path))
        #expect(FileManager.default.fileExists(atPath: data.path))
    }

    @Test func aiToolUninstallRemovesSelectedUniqueDataAndKeepsSharedData() throws {
        let (root, home, apps) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try makeApp(name: "Cursor", apps: apps)
        let unique = try makeData("Library/Application Support/Cursor/cache.bin", home: home)
        let shared = try makeData(".cursor/projects/transcript.jsonl", home: home)
        let backend = MockAIToolUninstallBackend(homeDirectory: home, allowedAppRoots: [apps])
        backend.installations = [AIToolInstallation(tool: .cursor, appPath: app.path)]
        let controller = AIToolUninstallController(backend: backend)
        controller.refresh()
        controller.toggleDataTarget("Library/Application Support/Cursor", for: .cursor)
        controller.setConfirmed(true, for: .cursor)

        let outcome = controller.execute(tool: .cursor, confirmed: true)
        #expect(outcome == .uninstalled(removedData: true))
        #expect(!FileManager.default.fileExists(atPath: app.path))
        #expect(!FileManager.default.fileExists(atPath: unique.path))
        #expect(FileManager.default.fileExists(atPath: shared.path))
        #expect(backend.trashCalls.contains { $0.lastPathComponent == "Cursor" })
        #expect(backend.trashCalls.contains { $0.path.hasSuffix("Library/Application Support/Cursor") })
    }

    @Test func aiToolUninstallBlocksRunningUnconfirmedUnsafeAndKeepsAppOnDataFailure() throws {
        let (root, home, apps) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try makeApp(name: "Codex", apps: apps)
        let data = try makeData("Library/Application Support/Codex/state.bin", home: home)
        let backend = MockAIToolUninstallBackend(homeDirectory: home, allowedAppRoots: [apps])
        backend.installations = [AIToolInstallation(tool: .codex, appPath: app.path)]
        let controller = AIToolUninstallController(backend: backend)
        controller.refresh()
        controller.setConfirmed(true, for: .codex)

        backend.running = [.codex]
        let running = controller.execute(tool: .codex, confirmed: true)
        #expect(running.title.contains("正在运行"))
        #expect(backend.trashCalls.isEmpty)

        backend.running = []
        let unconfirmed = controller.execute(tool: .codex, confirmed: false)
        #expect(unconfirmed.title.contains("确认"))
        #expect(backend.trashCalls.isEmpty)

        let systemBackend = MockAIToolUninstallBackend(homeDirectory: home, allowedAppRoots: [apps])
        systemBackend.installations = [
            AIToolInstallation(tool: .codex, appPath: "/System/Applications/Codex.app")
        ]
        let systemController = AIToolUninstallController(backend: systemBackend)
        systemController.refresh()
        systemController.setConfirmed(true, for: .codex)
        let unsafe = systemController.execute(tool: .codex, confirmed: true)
        #expect(unsafe.title.contains("应用程序目录"))
        #expect(systemBackend.trashCalls.isEmpty)

        controller.toggleDataTarget("Library/Application Support/Codex", for: .codex)
        backend.failNames = ["Codex"]
        let failed = controller.execute(tool: .codex, confirmed: true)
        #expect(failed.title.contains("数据移除失败"))
        #expect(FileManager.default.fileExists(atPath: app.path))
        #expect(FileManager.default.fileExists(atPath: data.path))
    }

    @Test func aiToolUninstallPreviewRendersOffscreenWithoutReadingHost() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let view = AIToolUninstallView(preview: true)
        let host = NSHostingView(rootView: view
            .environment(\.colorScheme, .dark)
            .frame(width: 700, height: 420)
            .background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 420),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        #expect(!window.isVisible && !app.isActive)
    }
}
