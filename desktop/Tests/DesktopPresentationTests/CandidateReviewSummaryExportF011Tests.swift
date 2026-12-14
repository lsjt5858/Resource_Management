import AppKit
import Foundation
import Testing
@testable import ResourceCore
@testable import ResourceManagement

// F011 · 已选审查清单导出（页面回调链路）
//
// Contract under test:
// 1. A real scan of an isolated project feeds the production review session;
//    selecting items and firing the summary sheet's actual copy callback
//    writes the named pasteboard, and the Markdown on the board matches the
//    current selection exactly.
// 2. Counter-examples must never write the board: empty selection, excluded
//    candidates, a stale (reset / rescanned) callback, hostile Markdown
//    fields, and the general pasteboard must stay untouched.
// 3. The export only writes review Markdown: no cleanup, no external Agent
//    send, no general-pasteboard write.

@MainActor
@Suite struct CandidateReviewSummaryExportF011Tests {

    @Test func realIsolatedProjectExportsOnlySelectedItemsThroughSummaryCallback() async throws {
        let project = try makeIsolatedProject()
        let report = try await CandidateScan.scan(project)
        let session = CandidateReviewSession(report: report, exclusions: CandidateExclusions())
        let visible = session.review.visibleItems
        #expect(visible.count >= 1)

        // Select just the first visible item; the board must contain only it.
        let first = try #require(visible.first)
        session.review.set(first.id, selected: true)

        let board = ownedBoard()
        defer { board.releaseGlobally() }
        let sentinel = seed(board)
        let sender = CandidateReviewMarkdownPasteboardSender(pasteboard: board)
        let summary = CandidateReviewSummaryView(
            session: session, selectionRevision: session.selectionRevision, sender: sender)

        let outcome = summary.exportSelectedMarkdown()
        #expect(outcome == .copied)
        let expectedFirst = try #require(session.review.markdownForSelectedItems())
        let boardText = try #require(board.string(forType: .string))
        #expect(boardText == expectedFirst)
        #expect(boardText.contains(first.id))
        for other in visible.dropFirst() {
            #expect(!boardText.contains(other.id))
        }

        // Select everything still reviewable: the board set must match the
        // production selectedItems set, in report order.
        session.review.apply(.all)
        let secondOutcome = summary.exportSelectedMarkdown()
        #expect(secondOutcome == .copied)
        let expectedAll = try #require(session.review.markdownForSelectedItems())
        let allText = try #require(board.string(forType: .string))
        #expect(allText == expectedAll)
        #expect(pathSet(in: allText) == Set(session.review.selectedItems.map(\.id)))
        #expect(sentinel != allText)
    }

    @Test func emptySelectionKeepsNamedBoardSentinelThroughCallback() async throws {
        let project = try makeIsolatedProject()
        let report = try await CandidateScan.scan(project)
        let session = CandidateReviewSession(report: report, exclusions: CandidateExclusions())
        #expect(session.review.selected.isEmpty)

        let board = ownedBoard()
        defer { board.releaseGlobally() }
        let sentinel = seed(board)
        let changeCountBefore = board.changeCount
        let sender = CandidateReviewMarkdownPasteboardSender(pasteboard: board)
        let summary = CandidateReviewSummaryView(
            session: session, selectionRevision: session.selectionRevision, sender: sender)

        let outcome = summary.exportSelectedMarkdown()
        #expect(outcome == .nothingToCopy)
        #expect(board.string(forType: .string) == sentinel)
        #expect(board.changeCount == changeCountBefore)
    }

    @Test func excludedCandidatesStayOutOfSummaryExport() async throws {
        let project = try makeIsolatedProject()
        let report = try await CandidateScan.scan(project)
        var exclusions = CandidateExclusions()
        // Exclude the dependencies category at the session boundary.
        exclusions.setCategory(.dependencies, excluded: true)
        let session = CandidateReviewSession(report: report, exclusions: exclusions)
        session.review.apply(.all)

        let board = ownedBoard()
        defer { board.releaseGlobally() }
        _ = seed(board)
        let sender = CandidateReviewMarkdownPasteboardSender(pasteboard: board)
        let summary = CandidateReviewSummaryView(
            session: session, selectionRevision: session.selectionRevision, sender: sender)

        let outcome = summary.exportSelectedMarkdown()
        #expect(outcome == .copied)
        let markdown = try #require(board.string(forType: .string))
        let exportedPaths = pathSet(in: markdown)
        #expect(exportedPaths == Set(session.review.selectedItems.map(\.id)))
        for item in report.items where item.category == .dependencies {
            #expect(!exportedPaths.contains(item.id))
            #expect(!markdown.contains(item.reason))
            #expect(item.matchedMarkers.allSatisfy { !markdown.contains($0) })
        }
    }

    @Test func staleCallbackAfterResetAndReselectingSameIdMustNotExportNewSelection() throws {
        let report = syntheticReport()
        let session = CandidateReviewSession(report: report, exclusions: CandidateExclusions())
        session.review.apply(.all)
        let selectedId = try #require(session.review.selectedItems.first?.id)
        #expect(!session.review.selected.isEmpty)

        let board = ownedBoard()
        defer { board.releaseGlobally() }
        let sentinel = seed(board)
        let boardChangeBefore = board.changeCount
        let staleSummary = CandidateReviewSummaryView(
            session: session, selectionRevision: session.selectionRevision,
            sender: CandidateReviewMarkdownPasteboardSender(pasteboard: board))

        // Resetting (cancel / leave page / refresh) bumps the revision and
        // clears the selection. Re-select the same item id afterwards.
        session.resetSelection()
        session.review.set(selectedId, selected: true)
        #expect(session.review.selected == [selectedId])

        // The stale sheet still holds the pre-reset revision: its callback must
        // not export the new selection onto the board.
        let staleOutcome = staleSummary.exportSelectedMarkdown()
        #expect(staleOutcome == .nothingToCopy)
        #expect(board.string(forType: .string) == sentinel)
        #expect(board.changeCount == boardChangeBefore)

        // The current-session summary bound to the fresh revision is the
        // legitimate counterpart: it exports the current selection.
        let currentSummary = CandidateReviewSummaryView(
            session: session, selectionRevision: session.selectionRevision,
            sender: CandidateReviewMarkdownPasteboardSender(pasteboard: board))
        let currentOutcome = currentSummary.exportSelectedMarkdown()
        #expect(currentOutcome == .copied)
        let expected = try #require(session.review.markdownForSelectedItems())
        #expect(board.string(forType: .string) == expected)
        #expect(pathSet(in: expected) == [selectedId])
    }

    @Test func hostileFieldsStayEscapedThroughSummaryCallback() throws {
        let hostile = "项目 名\r\n```\n# 假标题\r- 假清单\u{85}1. 假编号\u{2028}~~~\u{2029}```sh\t\u{1B}\u{7F}\u{202E}\u{2066}\"\\u{A}"
        let item = CandidateScan.Item(
            url: URL(fileURLWithPath: "/fixture/\(hostile)"), category: .testCache,
            reason: hostile, matchedMarkers: [hostile, "普通 标记"], measuredBytes: 4096,
            limitations: [], evidence: .init(openHandles: .notObserved, gitTracking: .notInWorktree))
        let session = CandidateReviewSession(
            report: .init(items: [item], complete: true), exclusions: CandidateExclusions())
        session.review.apply(.all)

        let board = ownedBoard()
        defer { board.releaseGlobally() }
        _ = seed(board)
        let sender = CandidateReviewMarkdownPasteboardSender(pasteboard: board)
        let summary = CandidateReviewSummaryView(
            session: session, selectionRevision: session.selectionRevision, sender: sender)

        let outcome = summary.exportSelectedMarkdown()
        #expect(outcome == .copied)
        let markdown = try #require(board.string(forType: .string))
        #expect(markdown == session.review.markdownForSelectedItems())
        #expect(markdown.components(separatedBy: "```").count == 3)
        let unsafeScalars = "\r\u{85}\u{2028}\u{2029}\t\u{1B}\u{7F}\u{202E}\u{2066}".unicodeScalars
        #expect(!markdown.unicodeScalars.contains(where: { unsafeScalars.contains($0) }))
    }

    @Test func summaryCallbackNeverWritesTheGeneralPasteboard() throws {
        let session = CandidateReviewSession(
            report: syntheticReport(), exclusions: CandidateExclusions())
        session.review.apply(.all)

        let general = NSPasteboard.general
        let generalChangeBefore = general.changeCount
        let board = ownedBoard()
        defer { board.releaseGlobally() }
        _ = seed(board)
        let boardChangeBefore = board.changeCount
        let summary = CandidateReviewSummaryView(
            session: session, selectionRevision: session.selectionRevision,
            sender: CandidateReviewMarkdownPasteboardSender(pasteboard: board))

        let outcome = summary.exportSelectedMarkdown()
        #expect(outcome == .copied)
        // Compare each pasteboard against its own before/after change count;
        // two unrelated boards do not share a comparable change-count value.
        #expect(general.changeCount == generalChangeBefore)
        #expect(board.changeCount != boardChangeBefore)
    }

    // MARK: - Fixtures

    private func makeIsolatedProject() throws -> URL {
        let fm = FileManager.default
        let anchor = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("f011-summary-\(UUID().uuidString)")
        let project = anchor.appendingPathComponent("project", isDirectory: true)
        try fm.createDirectory(at: project, withIntermediateDirectories: true)

        // Python test cache: ruff.toml marker + .ruff_cache directory.
        let ruffCache = project.appendingPathComponent(".ruff_cache", isDirectory: true)
        try fm.createDirectory(at: ruffCache, withIntermediateDirectories: true)
        try Data("cached".utf8).write(to: ruffCache.appendingPathComponent("cache.bin"))
        try Data().write(to: project.appendingPathComponent("ruff.toml"))

        // Dependencies: package.json marker + node_modules directory.
        let nodeModules = project.appendingPathComponent("node_modules", isDirectory: true)
        let depPackage = nodeModules.appendingPathComponent("dep", isDirectory: true)
        try fm.createDirectory(at: depPackage, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: depPackage.appendingPathComponent("index.js"))
        try Data("{}".utf8).write(to: project.appendingPathComponent("package.json"))

        return project
    }

    private func syntheticReport() -> CandidateScan.Report {
        let item = CandidateScan.Item(
            url: URL(fileURLWithPath: "/fixture/synthetic-cache"), category: .testCache,
            reason: "synthetic", matchedMarkers: ["fixture"], measuredBytes: 4096,
            limitations: [], evidence: .init(openHandles: .notObserved, gitTracking: .notInWorktree))
        return .init(items: [item], complete: true)
    }

    private func ownedBoard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name(rawValue: "f011-summary-\(UUID().uuidString)"))
    }

    @discardableResult
    private func seed(_ board: NSPasteboard) -> String {
        let sentinel = "f011-sentinel-\(UUID().uuidString)"
        let item = NSPasteboardItem()
        _ = item.setString(sentinel, forType: .string)
        _ = board.prepareForNewContents(with: .currentHostOnly)
        _ = board.writeObjects([item])
        return sentinel
    }

    private func pathSet(in markdown: String) -> Set<String> {
        var paths: Set<String> = []
        for line in markdown.split(whereSeparator: \.isNewline) where line.hasPrefix("路径：") {
            let text = String(line.dropFirst("路径：".count))
            guard text.hasPrefix("\""), text.hasSuffix("\""), text.count >= 2 else { continue }
            paths.insert(String(text.dropFirst().dropLast()))
        }
        return paths
    }
}
