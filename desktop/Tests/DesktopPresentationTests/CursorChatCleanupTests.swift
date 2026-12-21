import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceManagement

@MainActor private final class MockCursorChatBackend: CursorChatCleanupBackend {
    let homeDirectory: URL
    var running = false
    var targets: [CursorChatTarget] = []
    var incomplete: [String] = []
    var failNames: Set<String> = []
    var trashCalls: [URL] = []

    init(homeDirectory: URL) {
        self.homeDirectory = homeDirectory
    }

    func isCursorRunning() -> Bool { running }

    func scanTargets() -> (targets: [CursorChatTarget], incomplete: [String]) {
        (targets, incomplete)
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

@MainActor @Suite struct CursorChatCleanupTests {
    private func makeHome() throws -> (root: URL, home: URL, trash: URL) {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("cursor-chat-\(UUID())", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let trash = root.appendingPathComponent("trash", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        return (root, home, trash)
    }

    private func writeFile(_ relative: String, in home: URL, bytes: Int = 10) throws -> URL {
        let url = home.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: bytes).write(to: url)
        return url
    }

    @Test func cursorChatScanFindsFixedDatabasesAndSkipsSymlinks() throws {
        let (root, home, trash) = try makeHome()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try writeFile("Library/Application Support/Cursor/User/globalStorage/state.vscdb", in: home)
        _ = try writeFile("Library/Application Support/Cursor/User/globalStorage/state.vscdb-wal", in: home)
        _ = try writeFile("Library/Application Support/Cursor/User/globalStorage/conversation-search.db", in: home)
        _ = try writeFile("Library/Application Support/Cursor/User/workspaceStorage/ws1/state.vscdb", in: home)
        _ = try writeFile("Library/Application Support/Cursor/User/settings.json", in: home)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: home.appendingPathComponent("Library/Application Support/Cursor/User/workspaceStorage/link"),
            withDestinationURL: outside
        )
        let backend = ProcessCursorChatCleanupBackend(
            home: home,
            isRunning: { false },
            trashItem: { url in
                try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(UUID().uuidString))
            }
        )
        let controller = CursorChatCleanupController(backend: backend)
        controller.refresh()
        #expect(controller.targets.count == 4)
        #expect(controller.targets.contains { $0.relativePath.hasSuffix("globalStorage/state.vscdb") })
        #expect(controller.targets.contains { $0.relativePath.hasSuffix("globalStorage/state.vscdb-wal") })
        #expect(controller.targets.contains { $0.relativePath.hasSuffix("globalStorage/conversation-search.db") })
        #expect(controller.targets.contains { $0.relativePath.hasSuffix("workspaceStorage/ws1/state.vscdb") })
        #expect(!controller.targets.contains { $0.relativePath.hasSuffix("settings.json") })
        #expect(controller.incomplete.contains { $0.contains("符号链接") })
    }

    @Test func cursorChatExecuteRequiresConfirmationAndCursorQuitThenClearsSelected() throws {
        let (root, home, _) = try makeHome()
        defer { try? FileManager.default.removeItem(at: root) }
        let global = try writeFile("Library/Application Support/Cursor/User/globalStorage/state.vscdb", in: home)
        let workspace = try writeFile("Library/Application Support/Cursor/User/workspaceStorage/ws1/state.vscdb", in: home)
        let backend = MockCursorChatBackend(homeDirectory: home)
        backend.targets = [
            CursorChatTarget(id: "Library/Application Support/Cursor/User/globalStorage/state.vscdb", label: "全局", relativePath: "Library/Application Support/Cursor/User/globalStorage/state.vscdb", kind: .globalState, fileBytes: 10, lastModified: nil),
            CursorChatTarget(id: "Library/Application Support/Cursor/User/workspaceStorage/ws1/state.vscdb", label: "工作区", relativePath: "Library/Application Support/Cursor/User/workspaceStorage/ws1/state.vscdb", kind: .workspaceState, fileBytes: 10, lastModified: nil)
        ]
        let controller = CursorChatCleanupController(backend: backend)
        controller.refresh()
        let ids = Set(backend.targets.map(\.id))

        let unconfirmed = controller.execute(selectedIDs: ids, confirmed: false)
        #expect(unconfirmed.values.allSatisfy { $0.title.contains("确认") })
        #expect(backend.trashCalls.isEmpty)

        backend.running = true
        let running = controller.execute(selectedIDs: ids, confirmed: true)
        #expect(running.values.allSatisfy { $0.title.contains("退出 Cursor") })
        #expect(backend.trashCalls.isEmpty)

        backend.running = false
        let cleared = controller.execute(selectedIDs: ids, confirmed: true)
        #expect(cleared.values.allSatisfy { $0 == .cleared })
        #expect(backend.trashCalls.count == 2)
        #expect(!FileManager.default.fileExists(atPath: global.path))
        #expect(!FileManager.default.fileExists(atPath: workspace.path))
        #expect(controller.targets.isEmpty)
    }

    @Test func cursorChatBlocksUnsafePathUnknownAndFailure() throws {
        let (root, home, _) = try makeHome()
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = MockCursorChatBackend(homeDirectory: home)
        backend.targets = [
            CursorChatTarget(id: "unsafe", label: "不安全", relativePath: "Library/Application Support/Cursor/User/globalStorage/../evil", kind: .globalState, fileBytes: 1, lastModified: nil),
            CursorChatTarget(id: "Library/Application Support/Cursor/User/globalStorage/state.vscdb", label: "全局", relativePath: "Library/Application Support/Cursor/User/globalStorage/state.vscdb", kind: .globalState, fileBytes: 1, lastModified: nil)
        ]
        let controller = CursorChatCleanupController(backend: backend)
        controller.refresh()
        let unsafe = controller.execute(selectedIDs: ["unsafe"], confirmed: true)
        #expect(unsafe["unsafe"]?.title.contains("不安全") == true)
        #expect(backend.trashCalls.isEmpty)

        let unknown = controller.execute(selectedIDs: ["missing"], confirmed: true)
        #expect(unknown["missing"]?.title.contains("候选已变化") == true)

        let db = try writeFile("Library/Application Support/Cursor/User/globalStorage/state.vscdb", in: home)
        backend.failNames = ["state.vscdb"]
        let failed = controller.execute(selectedIDs: ["Library/Application Support/Cursor/User/globalStorage/state.vscdb"], confirmed: true)
        #expect(failed["Library/Application Support/Cursor/User/globalStorage/state.vscdb"]?.title.contains("失败") == true)
        #expect(FileManager.default.fileExists(atPath: db.path))
    }

    @Test func cursorChatPreviewRendersOffscreenWithoutReadingHost() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let view = CursorChatCleanupView(preview: true)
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
