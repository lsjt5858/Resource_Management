import AppKit
import Foundation

/// Sends the selected-items Markdown out of the review sheet. The boundary
/// lets tests target an independently named pasteboard, and lets the review
/// sheet map empty/failure outcomes to visible feedback.
///
/// The sender stays on the review sheet's main-actor domain; it is not
/// marked Sendable because pasteboard access must not cross actor boundaries.
public protocol CandidateReviewMarkdownSending {
    /// Returns true when the destination accepted the Markdown payload.
    func copy(_ markdown: String) -> Bool
}

/// Outcome of a copy attempt, mapped to review-sheet feedback.
public enum CandidateReviewCopyOutcome: Equatable, Sendable {
    /// The sender accepted the Markdown.
    case copied
    /// No selectable item remained in the current selection; nothing was sent.
    case nothingToCopy
    /// The destination rejected the payload.
    case copyFailed
}

/// Pasteboard-backed sender. The pasteboard is injected: tests pass a named
/// pasteboard they own and release; the review sheet supplies its pasteboard
/// when the copy button is actually clicked.
public struct CandidateReviewMarkdownPasteboardSender: CandidateReviewMarkdownSending {
    private let pasteboard: NSPasteboard

    public init(pasteboard: NSPasteboard) {
        self.pasteboard = pasteboard
    }

    public func copy(_ markdown: String) -> Bool {
        let item = NSPasteboardItem()
        guard item.setString(markdown, forType: .string) else { return false }
        _ = pasteboard.prepareForNewContents(with: .currentHostOnly)
        return pasteboard.writeObjects([item])
    }
}

public extension CandidateReview {
    /// Copies the current selection through `sender`. This only writes the
    /// review Markdown; it never authorizes a file operation or an external
    /// send.
    func copyMarkdown(using sender: some CandidateReviewMarkdownSending) -> CandidateReviewCopyOutcome {
        guard let markdown = markdownForSelectedItems() else { return .nothingToCopy }
        return sender.copy(markdown) ? .copied : .copyFailed
    }
}
