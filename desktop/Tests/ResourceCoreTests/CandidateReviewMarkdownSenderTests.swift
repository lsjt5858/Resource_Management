import AppKit
import Foundation
import Testing
@testable import ResourceCore

@Suite struct CandidateReviewMarkdownSenderTests {
    @Test func senderReplacesBoardSentinelWithMarkdownAndReadsItBack() throws {
        let cache = item("cache", .testCache, bytes: 12_345)
        var review = CandidateReview(report: .init(items: [cache], complete: true))
        review.apply(.all)
        let markdown = try #require(review.markdownForSelectedItems())

        let board = ownedBoard()
        defer { board.releaseGlobally() }
        let sentinel = "f011-sentinel-\(UUID().uuidString)"
        seed(board, sentinel: sentinel)

        let outcome = review.copyMarkdown(
            using: CandidateReviewMarkdownPasteboardSender(pasteboard: board))

        #expect(outcome == .copied)
        #expect(board.string(forType: .string) == markdown)
    }

    @Test func emptySelectionKeepsBoardSentinelAndDoesNotReplaceIt() throws {
        let review = CandidateReview(report: .init(items: [item("cache", .testCache)], complete: true))
        let board = ownedBoard()
        defer { board.releaseGlobally() }
        let sentinel = "f011-sentinel-\(UUID().uuidString)"
        seed(board, sentinel: sentinel)

        let outcome = review.copyMarkdown(
            using: CandidateReviewMarkdownPasteboardSender(pasteboard: board))

        #expect(outcome == .nothingToCopy)
        #expect(board.string(forType: .string) == sentinel)
    }

    @Test func rejectedSenderReportsCopyFailed() {
        struct FailingSender: CandidateReviewMarkdownSending {
            func copy(_ markdown: String) -> Bool { false }
        }
        var review = CandidateReview(report: .init(items: [item("cache", .testCache)], complete: true))
        review.apply(.all)
        #expect(review.copyMarkdown(using: FailingSender()) == .copyFailed)
    }

    private func ownedBoard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name(rawValue: "f011-review-markdown-\(UUID().uuidString)"))
    }

    private func seed(_ board: NSPasteboard, sentinel: String) {
        let item = NSPasteboardItem()
        _ = item.setString(sentinel, forType: .string)
        _ = board.prepareForNewContents(with: .currentHostOnly)
        _ = board.writeObjects([item])
    }

    private func item(_ name: String, _ category: CandidateScan.Category, bytes: Int64 = 4096,
                      limitations: Set<CandidateScan.Limitation> = []) -> CandidateScan.Item {
        CandidateScan.Item(url: URL(fileURLWithPath: "/fixture/" + name), category: category,
                           reason: "fixture", matchedMarkers: ["fixture"], measuredBytes: bytes,
                           limitations: limitations,
                           evidence: .init(openHandles: .notObserved, gitTracking: .notInWorktree))
    }
}
