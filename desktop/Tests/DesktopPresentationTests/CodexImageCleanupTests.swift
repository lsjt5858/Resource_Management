import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceManagement

@MainActor private final class MockCodexImageBackend: CodexImageCleanupBackend {
    let homeDirectory: URL
    var folders: [CodexOrphanImageFolder] = []
    var incomplete: [String] = []
    var trashCalls: [URL] = []

    init(homeDirectory: URL) {
        self.homeDirectory = homeDirectory
    }

    func scan() -> (folders: [CodexOrphanImageFolder], incomplete: [String]) {
        (folders, incomplete)
    }

    func trashItem(at url: URL) throws {
        trashCalls.append(url)
    }
}

@MainActor @Suite struct CodexImageCleanupTests {
    private func makeHome() throws -> (root: URL, home: URL, trash: URL) {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("codex-images-\(UUID())", isDirectory: true)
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

    @Test func codexImageScanListsOnlyUnreferencedSessionFolders() throws {
        let (root, home, _) = try makeHome()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try writeFile(".codex/generated_images/orphan/a.png", in: home, bytes: 10)
        _ = try writeFile(".codex/generated_images/active/b.png", in: home)
        _ = try writeFile(".codex/generated_images/archived/c.png", in: home)
        _ = try writeFile(".codex/generated_images/indexed/d.png", in: home)
        _ = try writeFile(".codex/sessions/2025/rollout-2025-01-01-active.jsonl", in: home)
        _ = try writeFile(".codex/archived_sessions/rollout-old-archived.jsonl", in: home)
        _ = try writeFile(".codex/session_index.jsonl", in: home, bytes: 8)
        let indexURL = home.appendingPathComponent(".codex/session_index.jsonl")
        try Data("indexed".utf8).write(to: indexURL)

        let backend = ProcessCodexImageCleanupBackend(home: home, trashItem: { _ in })
        let controller = CodexImageCleanupController(backend: backend)
        controller.refresh()
        #expect(controller.folders.map(\.sessionID) == ["orphan"])
        #expect(controller.folders.first?.fileCount == 1)
        #expect(controller.folders.first?.logicalBytes == 10)
        #expect(controller.incomplete.isEmpty)
    }

    @Test func codexImageExecuteMovesSelectedFolderAndRequiresConfirmation() throws {
        let (root, home, trash) = try makeHome()
        defer { try? FileManager.default.removeItem(at: root) }
        let orphan = try writeFile(".codex/generated_images/orphan/a.png", in: home, bytes: 10).deletingLastPathComponent()
        var trashed: [String] = []
        let backend = ProcessCodexImageCleanupBackend(
            home: home,
            trashItem: { url in
                let destination = trash.appendingPathComponent("\(trashed.count)-\(url.lastPathComponent)")
                try FileManager.default.moveItem(at: url, to: destination)
                trashed.append(url.lastPathComponent)
            }
        )
        let controller = CodexImageCleanupController(backend: backend)
        controller.refresh()
        let id = ".codex/generated_images/orphan"

        let unconfirmed = controller.execute(selectedIDs: [id], confirmed: false)
        #expect(unconfirmed[id]?.title.contains("确认") == true)
        #expect(FileManager.default.fileExists(atPath: orphan.path))

        let results = controller.execute(selectedIDs: [id], confirmed: true)
        #expect(results[id] == .movedToTrash)
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
        #expect(trashed == ["orphan"])
        #expect(controller.folders.isEmpty)
    }

    @Test func codexImageRechecksReferencesSkipsSymlinksAndBlocksUnsafePath() throws {
        let (root, home, _) = try makeHome()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try writeFile(".codex/generated_images/orphan/a.png", in: home)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: home.appendingPathComponent(".codex/generated_images/link"),
            withDestinationURL: outside
        )
        let backend = ProcessCodexImageCleanupBackend(home: home, trashItem: { _ in
            Issue.record("should not trash")
        })
        let controller = CodexImageCleanupController(backend: backend)
        controller.refresh()
        #expect(controller.folders.map(\.sessionID) == ["orphan"])
        #expect(controller.incomplete.contains { $0.contains("符号链接") })

        _ = try writeFile(".codex/sessions/2025/rollout-orphan.jsonl", in: home)
        let changed = controller.execute(selectedIDs: [".codex/generated_images/orphan"], confirmed: true)
        #expect(changed[".codex/generated_images/orphan"]?.title.contains("候选已变化") == true)

        let mock = MockCodexImageBackend(homeDirectory: home)
        mock.folders = [
            CodexOrphanImageFolder(id: ".codex/generated_images/../evil", sessionID: "evil", relativePath: ".codex/generated_images/../evil", fileCount: 1, logicalBytes: 1, lastModified: nil)
        ]
        let unsafeController = CodexImageCleanupController(backend: mock)
        unsafeController.refresh()
        let unsafe = unsafeController.execute(selectedIDs: [".codex/generated_images/../evil"], confirmed: true)
        #expect(unsafe[".codex/generated_images/../evil"]?.title.contains("不安全") == true)
        #expect(mock.trashCalls.isEmpty)
    }

    @Test func codexImagePreviewRendersOffscreenWithoutReadingHost() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let view = CodexImageCleanupView(preview: true)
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
