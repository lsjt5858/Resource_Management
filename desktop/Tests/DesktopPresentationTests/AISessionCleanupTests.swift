import AppKit
import Foundation
import SwiftUI
import Testing
import Vision
@testable import ResourceCore
@testable import ResourceManagement

@MainActor @Suite struct AISessionCleanupTests {
    private func makeHome() throws -> (root: URL, home: URL, trash: URL) {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("ai-session-cleanup-\(UUID())", isDirectory: true)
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

    private func makeController(
        home: URL,
        trash: URL,
        now: Date
    ) -> (AISessionCleanupController, () -> [String]) {
        var trashed: [String] = []
        let backend = ProcessAISessionCleanupBackend(
            home: home,
            now: { now },
            trashItem: { url in
                let destination = trash.appendingPathComponent("\(trashed.count)-\(url.lastPathComponent)")
                try FileManager.default.moveItem(at: url, to: destination)
                trashed.append(url.lastPathComponent)
            }
        )
        return (AISessionCleanupController(backend: backend), { trashed })
    }

    @Test func sessionCleanupScansClaudeCodexPiAndMovesSelectedToTrash() async throws {
        let (root, home, trash) = try makeHome()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let old = now.addingTimeInterval(-40 * 86_400)
        let recent = now.addingTimeInterval(-1 * 86_400)
        let claudeOld = try writeSession(".claude/projects/p1/old-claude.jsonl", in: home, modified: old)
        _ = try writeSession(".claude/projects/p1/new-claude.jsonl", in: home, modified: recent)
        let codexOld = try writeSession(".codex/sessions/2025/01/old-codex.jsonl", in: home, modified: old)
        let codexArchived = try writeSession(".codex/archived_sessions/old-archived.jsonl", in: home, modified: old)
        let piOld = try writeSession(".pi/agent/sessions/--proj--/old-pi.jsonl", in: home, modified: old)
        _ = try writeSession(".pi/agent/sessions/--proj--/new-pi.jsonl", in: home, modified: recent)

        let (controller, trashed) = makeController(home: home, trash: trash, now: now)
        let report = await controller.scan(days: 30)
        #expect(report.retentionDays == 30)
        #expect(report.candidates.map(\.id).sorted() == [
            ".claude/projects/p1/old-claude.jsonl",
            ".codex/archived_sessions/old-archived.jsonl",
            ".codex/sessions/2025/01/old-codex.jsonl",
            ".pi/agent/sessions/--proj--/old-pi.jsonl"
        ])
        #expect(report.candidates.map(\.tool).contains("Claude Code"))
        #expect(report.candidates.map(\.tool).contains("Codex"))
        #expect(report.candidates.map(\.tool).contains("Pi"))

        let selected: Set<String> = [
            ".claude/projects/p1/old-claude.jsonl",
            ".codex/sessions/2025/01/old-codex.jsonl",
            ".codex/archived_sessions/old-archived.jsonl",
            ".pi/agent/sessions/--proj--/old-pi.jsonl"
        ]
        let results = controller.execute(tool: nil, days: 30, selectedIDs: selected, confirmed: true)
        #expect(results.values.allSatisfy { $0 == .movedToTrash })
        #expect(trashed().count == 4)
        for url in [claudeOld, codexOld, codexArchived, piOld] {
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
        #expect(FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude/projects/p1/new-claude.jsonl").path))
        #expect(FileManager.default.fileExists(atPath: home.appendingPathComponent(".pi/agent/sessions/--proj--/new-pi.jsonl").path))
    }

    @Test func sessionCleanupRequiresConfirmationAndRevalidatesRetention() async throws {
        let (root, home, trash) = try makeHome()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let old = now.addingTimeInterval(-40 * 86_400)
        let claudeOld = try writeSession(".claude/projects/p1/old.jsonl", in: home, modified: old)
        let codexOld = try writeSession(".codex/sessions/old.jsonl", in: home, modified: old)
        let (controller, trashed) = makeController(home: home, trash: trash, now: now)
        _ = await controller.scan(days: 30)

        let unconfirmed = controller.execute(
            tool: nil,
            days: 30,
            selectedIDs: [".claude/projects/p1/old.jsonl"],
            confirmed: false
        )
        #expect(unconfirmed[".claude/projects/p1/old.jsonl"]?.title.contains("确认") == true)
        #expect(FileManager.default.fileExists(atPath: claudeOld.path))

        // 扫描后文件被更新：执行前重新核对修改时间并阻止。
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: codexOld.path)
        let stale = controller.execute(
            tool: "Codex",
            days: 30,
            selectedIDs: [".codex/sessions/old.jsonl"],
            confirmed: true
        )
        #expect(stale[".codex/sessions/old.jsonl"]?.title.contains("不再满足") == true)
        #expect(FileManager.default.fileExists(atPath: codexOld.path))
        #expect(trashed().isEmpty)

        // 工具与候选不匹配时阻止。
        let wrongTool = controller.execute(
            tool: "Claude Code",
            days: 30,
            selectedIDs: [".codex/sessions/old.jsonl"],
            confirmed: true
        )
        #expect(wrongTool[".codex/sessions/old.jsonl"]?.title.contains("候选已变化") == true)
    }

    @Test func sessionCleanupScansCursorTranscriptsOnly() async throws {
        let (root, home, trash) = try makeHome()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let old = now.addingTimeInterval(-40 * 86_400)
        let recent = now.addingTimeInterval(-1 * 86_400)
        let transcript = try writeSession(
            ".cursor/projects/ws1/agent-transcripts/chat-1/chat-1.jsonl",
            in: home,
            modified: old
        )
        _ = try writeSession(
            ".cursor/projects/ws1/agent-transcripts/chat-2/chat-2.jsonl",
            in: home,
            modified: recent
        )
        let unrelated = try writeSession(".cursor/projects/ws1/other.jsonl", in: home, modified: old)

        let (controller, trashed) = makeController(home: home, trash: trash, now: now)
        let report = await controller.scan(days: 30)
        #expect(report.candidates.map(\.id) == [
            ".cursor/projects/ws1/agent-transcripts/chat-1/chat-1.jsonl"
        ])
        #expect(report.candidates.first?.tool == "Cursor 文本副本")
        #expect(!report.candidates.contains { $0.id.hasSuffix("other.jsonl") })

        let results = controller.execute(
            tool: "Cursor 文本副本",
            days: 30,
            selectedIDs: [".cursor/projects/ws1/agent-transcripts/chat-1/chat-1.jsonl"],
            confirmed: true
        )
        #expect(results[".cursor/projects/ws1/agent-transcripts/chat-1/chat-1.jsonl"] == .movedToTrash)
        #expect(!FileManager.default.fileExists(atPath: transcript.path))
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
        #expect(trashed() == ["chat-1.jsonl"])
    }

    @Test func sessionCleanupSkipsSymlinksAndReportsIncomplete() async throws {
        let (root, home, trash) = try makeHome()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let old = now.addingTimeInterval(-40 * 86_400)
        let outside = root.appendingPathComponent("outside.jsonl")
        try Data("secret".utf8).write(to: outside)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: outside.path)
        let piDir = home.appendingPathComponent(".pi/agent/sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: piDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: piDir.appendingPathComponent("link.jsonl"), withDestinationURL: outside)
        let (controller, trashed) = makeController(home: home, trash: trash, now: now)
        let report = await controller.scan(days: 30)
        #expect(!report.candidates.contains { $0.id.contains("link.jsonl") })
        #expect(FileManager.default.fileExists(atPath: outside.path))
        #expect(trashed().isEmpty)
    }

    @Test func sessionCleanupPreviewRendersOffscreenWithoutReadingHost() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let view = AISessionCleanupView(preview: true)
        let host = NSHostingView(rootView: view
            .environment(\.colorScheme, .dark)
            .frame(width: 700, height: 480)
            .background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 480),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        #expect(!window.isVisible && !app.isActive)
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let cg = try #require(rep.cgImage)
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        try VNImageRequestHandler(cgImage: cg).perform([request])
        let text = (request.results ?? [])
            .compactMap { $0.topCandidates(1).first?.string.filter { !$0.isWhitespace } }
            .joined(separator: "\n")
        #expect(text.contains("文件型AI会话清理"), "\(text)")
    }
}
