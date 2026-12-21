import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceManagement

@MainActor private final class MockCodexProjectBackend: CodexProjectCleanupBackend {
    let homeDirectory: URL
    var folders: [CodexProjectFolder] = []
    var incomplete: [String] = []
    var failNames: Set<String> = []
    var trashCalls: [URL] = []

    init(homeDirectory: URL) {
        self.homeDirectory = homeDirectory
    }

    func scan() -> (folders: [CodexProjectFolder], incomplete: [String]) {
        (folders, incomplete)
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

@MainActor @Suite struct CodexProjectCleanupTests {
    private func makeHome() throws -> (root: URL, home: URL, trash: URL) {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("codex-projects-\(UUID())", isDirectory: true)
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

    @Test func codexProjectScanFindsTwoLevelFoldersAndSkipsSymlinks() throws {
        let (root, home, trash) = try makeHome()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try writeFile("Documents/Codex/2026-10-18/chat-a/work/a.txt", in: home, bytes: 10)
        _ = try writeFile("Documents/Codex/2026-10-18/chat-b/outputs/b.bin", in: home, bytes: 20)
        _ = try writeFile("Documents/Codex/README.txt", in: home, bytes: 5)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: home.appendingPathComponent("Documents/Codex/2026-10-18/link"),
            withDestinationURL: outside
        )
        var trashed: [String] = []
        let backend = ProcessCodexProjectCleanupBackend(
            home: home,
            trashItem: { url in
                let destination = trash.appendingPathComponent("\(trashed.count)-\(url.lastPathComponent)")
                try FileManager.default.moveItem(at: url, to: destination)
                trashed.append(url.lastPathComponent)
            }
        )
        let controller = CodexProjectCleanupController(backend: backend)
        controller.refresh()
        #expect(controller.folders.map(\.name) == ["chat-a", "chat-b"])
        #expect(controller.folders.first { $0.name == "chat-a" }?.logicalBytes == 10)
        #expect(controller.folders.first { $0.name == "chat-b" }?.logicalBytes == 20)
        #expect(controller.incomplete.contains { $0.contains("符号链接") })
        #expect(controller.folders.allSatisfy { $0.relativePath.hasPrefix("Documents/Codex/") })
    }

    @Test func codexProjectExecuteMovesSelectedFolderAndRequiresConfirmation() throws {
        let (root, home, trash) = try makeHome()
        defer { try? FileManager.default.removeItem(at: root) }
        let chatA = try writeFile("Documents/Codex/2026-10-18/chat-a/work/a.txt", in: home).deletingLastPathComponent().deletingLastPathComponent()
        let chatB = try writeFile("Documents/Codex/2026-10-18/chat-b/work/b.txt", in: home).deletingLastPathComponent().deletingLastPathComponent()
        var trashed: [String] = []
        let backend = ProcessCodexProjectCleanupBackend(
            home: home,
            trashItem: { url in
                let destination = trash.appendingPathComponent("\(trashed.count)-\(url.lastPathComponent)")
                try FileManager.default.moveItem(at: url, to: destination)
                trashed.append(url.lastPathComponent)
            }
        )
        let controller = CodexProjectCleanupController(backend: backend)
        controller.refresh()
        let id = "Documents/Codex/2026-10-18/chat-a"

        let unconfirmed = controller.execute(selectedIDs: [id], confirmed: false)
        #expect(unconfirmed[id]?.title.contains("确认") == true)
        #expect(FileManager.default.fileExists(atPath: chatA.path))

        let results = controller.execute(selectedIDs: [id], confirmed: true)
        #expect(results[id] == .movedToTrash)
        #expect(!FileManager.default.fileExists(atPath: chatA.path))
        #expect(FileManager.default.fileExists(atPath: chatB.path))
        #expect(trashed == ["chat-a"])
        #expect(!controller.folders.contains { $0.id == id })
    }

    @Test func codexProjectBlocksUnsafePathUnknownAndFailure() throws {
        let (root, home, _) = try makeHome()
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = MockCodexProjectBackend(homeDirectory: home)
        backend.folders = [
            CodexProjectFolder(id: "Documents/Codex/../evil", name: "evil", relativePath: "Documents/Codex/../evil", lastModified: nil, logicalBytes: nil, isPartial: false),
            CodexProjectFolder(id: "Documents/Codex/2026-10-18/chat-a", name: "chat-a", relativePath: "Documents/Codex/2026-10-18/chat-a", lastModified: nil, logicalBytes: 1, isPartial: false)
        ]
        let controller = CodexProjectCleanupController(backend: backend)
        controller.refresh()
        let unsafe = controller.execute(selectedIDs: ["Documents/Codex/../evil"], confirmed: true)
        #expect(unsafe["Documents/Codex/../evil"]?.title.contains("不安全") == true)
        #expect(backend.trashCalls.isEmpty)

        let unknown = controller.execute(selectedIDs: ["missing"], confirmed: true)
        #expect(unknown["missing"]?.title.contains("候选已变化") == true)
        #expect(backend.trashCalls.isEmpty)

        let folderURL = home.appendingPathComponent("Documents/Codex/2026-10-18/chat-a")
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        backend.failNames = ["chat-a"]
        let failed = controller.execute(selectedIDs: ["Documents/Codex/2026-10-18/chat-a"], confirmed: true)
        #expect(failed["Documents/Codex/2026-10-18/chat-a"]?.title.contains("失败") == true)
    }

    @Test func codexProjectPreviewRendersOffscreenWithoutReadingHost() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let view = CodexProjectCleanupView(preview: true)
        let host = NSHostingView(rootView: view
            .environment(\.colorScheme, .dark)
            .frame(width: 700, height: 320)
            .background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 320),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        #expect(!window.isVisible && !app.isActive)
    }
}
