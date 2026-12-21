import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceManagement

@MainActor private final class MockToolDatabaseBackend: ToolDatabaseConversationCleanupBackend {
    let homeDirectory: URL
    var running = false
    var candidates: [ToolDatabaseConversation] = []
    var incomplete: [String] = []
    var result: ToolDatabaseCleanupBackendResult
    var cleanupCalls: [(ids: Set<String>, backupDirectory: URL)] = []

    init(homeDirectory: URL, result: ToolDatabaseCleanupBackendResult) {
        self.homeDirectory = homeDirectory
        self.result = result
    }

    func isCodexRunning() -> Bool { running }

    func scanOldConversations(days: Int, now: Date) -> (candidates: [ToolDatabaseConversation], incomplete: [String]) {
        (candidates, incomplete)
    }

    func cleanup(ids: Set<String>, backupDirectory: URL) -> ToolDatabaseCleanupBackendResult {
        cleanupCalls.append((ids, backupDirectory))
        return result
    }
}

@MainActor @Suite struct ToolDatabaseConversationCleanupTests {
    private func makeHome() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("tool-db-cleanup-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test func toolDatabaseCleanupRequiresConfirmationAndCodexQuitThenClearsSelected() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let backup = home.appendingPathComponent("backup.sqlite")
        let backend = MockToolDatabaseBackend(homeDirectory: home, result: .completed(backupURL: backup))
        backend.candidates = [
            ToolDatabaseConversation(id: "old-thread", updatedAt: Date(timeIntervalSince1970: 1_700_000_000), rolloutPath: nil)
        ]
        let controller = ToolDatabaseConversationCleanupController(backend: backend)
        controller.scan(days: 30, now: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(controller.candidates.map(\.id) == ["old-thread"])

        let unconfirmed = controller.execute(selectedIDs: ["old-thread"], confirmed: false)
        #expect(unconfirmed["old-thread"]?.title.contains("确认") == true)
        #expect(backend.cleanupCalls.isEmpty)

        backend.running = true
        let running = controller.execute(selectedIDs: ["old-thread"], confirmed: true)
        #expect(running["old-thread"]?.title.contains("退出 Codex") == true)
        #expect(backend.cleanupCalls.isEmpty)

        backend.running = false
        let cleared = controller.execute(selectedIDs: ["old-thread"], confirmed: true)
        #expect(cleared["old-thread"] == .cleared(backupPath: backup.path))
        #expect(backend.cleanupCalls.count == 1)
        #expect(backend.cleanupCalls.first?.ids == ["old-thread"])
        #expect(backend.cleanupCalls.first?.backupDirectory.lastPathComponent == "ToolDatabaseConversations")
        #expect(controller.candidates.isEmpty)
        #expect(controller.lastMessage?.contains("恢复副本") == true)
    }

    @Test func toolDatabaseCleanupHandlesEmptyUnknownAndFailure() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let backend = MockToolDatabaseBackend(
            homeDirectory: home,
            result: .failed("清理数据库对话失败，已保留恢复副本。")
        )
        backend.candidates = [
            ToolDatabaseConversation(id: "old-thread", updatedAt: Date(timeIntervalSince1970: 1_700_000_000), rolloutPath: nil)
        ]
        let controller = ToolDatabaseConversationCleanupController(backend: backend)
        controller.scan(days: 30, now: Date(timeIntervalSince1970: 1_800_000_000))

        let empty = controller.execute(selectedIDs: [], confirmed: true)
        #expect(empty.isEmpty)
        #expect(controller.lastMessage?.contains("未选择") == true)

        let unknown = controller.execute(selectedIDs: ["missing"], confirmed: true)
        #expect(unknown["missing"]?.title.contains("候选已变化") == true)
        #expect(backend.cleanupCalls.isEmpty)

        let failed = controller.execute(selectedIDs: ["old-thread"], confirmed: true)
        #expect(failed["old-thread"]?.title.contains("失败") == true)
        #expect(backend.cleanupCalls.count == 1)
        #expect(controller.candidates.count == 1)
    }

    @Test func toolDatabaseBackendParsesThreadsAndCreatesBackupBeforeDelete() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let codex = home.appendingPathComponent(".codex", isDirectory: true)
        try FileManager.default.createDirectory(at: codex, withIntermediateDirectories: true)
        try Data("sqlite".utf8).write(to: codex.appendingPathComponent("state_5.sqlite"))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fixture = "old-thread\t1700000000\t\nnew-thread\t1799999000\t\n"
        var commands: [[String]] = []
        let backend = ProcessToolDatabaseConversationCleanupBackend(
            home: home,
            runner: { _, arguments in
                commands.append(arguments)
                if let sql = arguments.last, sql.hasPrefix("SELECT ") {
                    return (0, fixture, "")
                }
                if let sql = arguments.last, sql.hasPrefix("VACUUM INTO '") {
                    let start = sql.index(after: sql.firstIndex(of: "'")!)
                    let end = sql.lastIndex(of: "'")!
                    let path = String(sql[start..<end])
                    try? Data("backup".utf8).write(to: URL(fileURLWithPath: path))
                    return (0, "", "")
                }
                return (0, "", "")
            },
            isRunning: { false }
        )
        let scanned = backend.scanOldConversations(days: 30, now: now)
        #expect(scanned.candidates.map(\.id) == ["old-thread"])
        #expect(commands.first?.first == "-readonly")

        let result = backend.cleanup(
            ids: ["old-thread"],
            backupDirectory: home.appendingPathComponent("backups", isDirectory: true)
        )
        guard case .completed(let backupURL) = result else {
            Issue.record("cleanup should succeed with backup")
            return
        }
        #expect(FileManager.default.fileExists(atPath: backupURL.path))
        #expect(commands.count == 3)
        #expect(commands[1].last?.hasPrefix("VACUUM INTO '") == true)
        #expect(commands[2].last == "DELETE FROM threads WHERE id IN ('old-thread');")

        let invalid = backend.cleanup(ids: ["bad'id"], backupDirectory: home.appendingPathComponent("backups"))
        guard case .failed(let reason) = invalid else {
            Issue.record("invalid identifier should fail")
            return
        }
        #expect(reason.contains("标识无效"))
    }

    @Test func toolDatabaseCleanupPreviewRendersOffscreenWithoutReadingHost() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let view = ToolDatabaseConversationCleanupView(preview: true)
        let host = NSHostingView(rootView: view
            .environment(\.colorScheme, .dark)
            .frame(width: 700, height: 340)
            .background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 340),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        #expect(!window.isVisible && !app.isActive)
    }
}
