import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor @Suite struct AIClaudeDuplicateTests {
    private func makeHome() throws -> (root: URL, home: URL, trash: URL) {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("claude-duplicate-\(UUID())", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let trash = root.appendingPathComponent("trash", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        return (root, home, trash)
    }

    private func writeSession(_ relative: String, in home: URL, modified: Date, bytes: Int = 64) throws -> URL {
        let url = home.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: bytes).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        return url
    }

    private func makeController(home: URL, trash: URL) -> (AIClaudeDuplicateController, () -> [String]) {
        var trashed: [String] = []
        let backend = ProcessAIClaudeDuplicateBackend(
            home: home,
            trashItem: { url in
                let destination = trash.appendingPathComponent("\(trashed.count)-\(url.lastPathComponent)")
                try FileManager.default.moveItem(at: url, to: destination)
                trashed.append(url.lastPathComponent)
            }
        )
        return (AIClaudeDuplicateController(backend: backend), { trashed })
    }

    @Test func claudeDuplicateScanKeepsNewestAndListsOlderCopies() async throws {
        let (root, home, trash) = try makeHome()
        defer { try? FileManager.default.removeItem(at: root) }
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = old.addingTimeInterval(3600)
        _ = try writeSession(".claude/projects/old/session-1.jsonl", in: home, modified: old)
        _ = try writeSession(".claude/projects/current/session-1.jsonl", in: home, modified: newer)
        _ = try writeSession(".claude/projects/current/unique.jsonl", in: home, modified: old)
        _ = try writeSession(".claude/projects/old/notes.txt", in: home, modified: old)
        let (controller, trashed) = makeController(home: home, trash: trash)

        let report = await controller.scan()
        #expect(report.scannedCount == 3)
        #expect(report.duplicates.count == 1)
        let duplicate = try #require(report.duplicates.first)
        #expect(duplicate.id == ".claude/projects/old/session-1.jsonl")
        #expect(duplicate.keptPath == ".claude/projects/current/session-1.jsonl")
        #expect(duplicate.sessionID == "session-1.jsonl")
        #expect(trashed().isEmpty)
    }

    @Test func claudeDuplicateExecuteMovesSelectedToTrashAndRequiresConfirmation() async throws {
        let (root, home, trash) = try makeHome()
        defer { try? FileManager.default.removeItem(at: root) }
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = old.addingTimeInterval(3600)
        let oldURL = try writeSession(".claude/projects/old/session-1.jsonl", in: home, modified: old)
        let keptURL = try writeSession(".claude/projects/current/session-1.jsonl", in: home, modified: newer)
        let (controller, trashed) = makeController(home: home, trash: trash)
        _ = await controller.scan()
        let id = ".claude/projects/old/session-1.jsonl"

        let unconfirmed = controller.execute(selectedIDs: [id], confirmed: false)
        #expect(unconfirmed[id]?.title.contains("确认") == true)
        #expect(FileManager.default.fileExists(atPath: oldURL.path))

        let unknown = controller.execute(selectedIDs: [".claude/projects/current/session-1.jsonl"], confirmed: true)
        #expect(unknown[".claude/projects/current/session-1.jsonl"]?.title.contains("候选已变化") == true)
        #expect(FileManager.default.fileExists(atPath: keptURL.path))

        let results = controller.execute(selectedIDs: [id], confirmed: true)
        #expect(results[id] == .movedToTrash)
        #expect(!FileManager.default.fileExists(atPath: oldURL.path))
        #expect(FileManager.default.fileExists(atPath: keptURL.path))
        #expect(trashed() == ["session-1.jsonl"])
    }

    @Test func claudeDuplicateBlocksMissingOrChangedKeptCopy() async throws {
        let (root, home, trash) = try makeHome()
        defer { try? FileManager.default.removeItem(at: root) }
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = old.addingTimeInterval(3600)
        let oldURL = try writeSession(".claude/projects/old/session-1.jsonl", in: home, modified: old)
        let keptURL = try writeSession(".claude/projects/current/session-1.jsonl", in: home, modified: newer)
        let (controller, trashed) = makeController(home: home, trash: trash)
        _ = await controller.scan()
        let id = ".claude/projects/old/session-1.jsonl"

        try FileManager.default.removeItem(at: keptURL)
        let missing = controller.execute(selectedIDs: [id], confirmed: true)
        #expect(missing[id]?.title.contains("最新副本") == true)
        #expect(FileManager.default.fileExists(atPath: oldURL.path))
        #expect(trashed().isEmpty)

        _ = try writeSession(".claude/projects/current/session-1.jsonl", in: home, modified: old.addingTimeInterval(-60))
        let changed = controller.execute(selectedIDs: [id], confirmed: true)
        #expect(changed[id]?.title.contains("最新副本已变化") == true)
        #expect(FileManager.default.fileExists(atPath: oldURL.path))
        #expect(trashed().isEmpty)
    }

    @Test func claudeDuplicatePreviewRendersOffscreenWithoutReadingHost() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let view = AIClaudeDuplicateView(preview: true)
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
