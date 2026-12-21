import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceManagement

@MainActor private final class MockDatabaseVacuumBackend: AIToolDatabaseVacuumBackend {
    let homeDirectory: URL
    var entries: [AIToolDatabaseEntry] = []
    var running: Set<AIToolDatabaseTool> = []
    var result: AIToolDatabaseVacuumBackendResult
    var vacuumCalls: [(database: URL, backupDirectory: URL)] = []
    var inspectCount = 0

    init(homeDirectory: URL, result: AIToolDatabaseVacuumBackendResult) {
        self.homeDirectory = homeDirectory
        self.result = result
    }

    func inspect() -> [AIToolDatabaseEntry] {
        inspectCount += 1
        return entries
    }

    func isRunning(_ tool: AIToolDatabaseTool) -> Bool {
        running.contains(tool)
    }

    func vacuum(database: URL, backupDirectory: URL) -> AIToolDatabaseVacuumBackendResult {
        vacuumCalls.append((database, backupDirectory))
        return result
    }
}

@MainActor @Suite struct AIToolDatabaseVacuumTests {
    private func makeHome() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("ai-db-vacuum-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func entry(
        id: String = "cursor.global",
        tool: AIToolDatabaseTool = .cursor,
        relativePath: String = "Library/Application Support/Cursor/User/globalStorage/state.vscdb",
        state: AIToolDatabaseEntry.State = .ready
    ) -> AIToolDatabaseEntry {
        AIToolDatabaseEntry(
            id: id, tool: tool, label: "测试数据库", relativePath: relativePath,
            fileBytes: 1024, pageCount: 4, freelistCount: 1, freeBytes: 256, state: state
        )
    }

    @Test func databaseVacuumRequiresConfirmationChecksRunningAndCreatesBackup() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let db = home.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
        try FileManager.default.createDirectory(at: db.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("sqlite".utf8).write(to: db)
        let backup = home.appendingPathComponent("backup.bak")
        let backend = MockDatabaseVacuumBackend(homeDirectory: home, result: .completed(backupURL: backup))
        backend.entries = [entry()]
        let controller = AIToolDatabaseVacuumController(backend: backend)
        controller.refresh()
        #expect(controller.entries.count == 1)

        let unconfirmed = controller.vacuum(id: "cursor.global", confirmed: false)
        #expect(unconfirmed.title.contains("确认"))
        #expect(backend.vacuumCalls.isEmpty)

        backend.running = [.cursor]
        let running = controller.vacuum(id: "cursor.global", confirmed: true)
        #expect(running.title.contains("先退出"))
        #expect(backend.vacuumCalls.isEmpty)

        backend.running = []
        let completed = controller.vacuum(id: "cursor.global", confirmed: true)
        #expect(completed == .completed(backupPath: backup.path))
        #expect(backend.vacuumCalls.count == 1)
        #expect(backend.vacuumCalls.first?.database.path == db.standardizedFileURL.path)
        #expect(backend.vacuumCalls.first?.backupDirectory.lastPathComponent == "AIToolDatabases")
        #expect(backend.inspectCount >= 2)
    }

    @Test func databaseVacuumBlocksHealthyNotSQLiteUnsafeAndSymlinkTargets() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let outside = home.deletingLastPathComponent().appendingPathComponent("outside-\(UUID()).db")
        try Data("outside".utf8).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        let db = home.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
        try FileManager.default.createDirectory(at: db.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: db, withDestinationURL: outside)

        let backend = MockDatabaseVacuumBackend(homeDirectory: home, result: .completed(backupURL: home.appendingPathComponent("b")))
        backend.entries = [
            entry(id: "healthy", state: .healthy),
            entry(id: "not.sqlite", state: .notSQLite),
            entry(id: "unsafe", relativePath: "../outside.db"),
            entry(id: "symlink")
        ]
        let controller = AIToolDatabaseVacuumController(backend: backend)
        controller.refresh()

        #expect(controller.vacuum(id: "healthy", confirmed: true).title.contains("无需压缩"))
        #expect(controller.vacuum(id: "not.sqlite", confirmed: true).title.contains("不可压缩"))
        #expect(controller.vacuum(id: "unsafe", confirmed: true).title.contains("不安全"))
        #expect(controller.vacuum(id: "symlink", confirmed: true).title.contains("符号链接"))
        #expect(backend.vacuumCalls.isEmpty)
    }

    @Test func databaseVacuumRecordsBackendFailure() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let db = home.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
        try FileManager.default.createDirectory(at: db.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("sqlite".utf8).write(to: db)
        let backend = MockDatabaseVacuumBackend(homeDirectory: home, result: .failed("压缩数据库失败，已保留恢复副本。"))
        backend.entries = [entry()]
        let controller = AIToolDatabaseVacuumController(backend: backend)
        controller.refresh()
        let outcome = controller.vacuum(id: "cursor.global", confirmed: true)
        #expect(outcome == .failed("压缩数据库失败，已保留恢复副本。"))
        #expect(controller.lastMessage?.contains("失败") == true)
    }

    @Test func databaseVacuumPreviewRendersOffscreenWithoutReadingHost() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let view = AIToolDatabaseVacuumView(preview: true)
        let host = NSHostingView(rootView: view
            .environment(\.colorScheme, .dark)
            .frame(width: 700, height: 360)
            .background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 360),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        #expect(!window.isVisible && !app.isActive)
    }
}
