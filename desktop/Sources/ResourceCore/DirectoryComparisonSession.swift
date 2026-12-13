import Foundation

/// In-memory history for one selected directory. No path normalization is done:
/// matching a pathname does not prove a stable volume or directory identity.
public struct DirectoryComparisonSession: Sendable {
    public struct Result: Equatable, Sendable {
        public let total: DirectoryGrowth
        public let childComparison: DirectoryGrowth.ChildComparison?
        public let directComparison: DirectoryGrowth.DirectComparison?
        public var childIncreases: [DirectoryGrowth.ChildChange]? { childComparison?.largestIncreases }
    }

    private var previous: DiskReport?
    public private(set) var result: Result?

    public init() {}

    /// Call only for a result accepted by the current request's generation guard.
    /// A partial or foreign result breaks the pair; don't bridge a failed scan.
    public mutating func accept(_ report: DiskReport, forSelectedPath path: String, childLimit: Int = 5) {
        guard report.path.utf8.elementsEqual(path.utf8),
              DirectoryGrowth.compare(earlier: report, later: report) == .unchanged else {
            clear()
            return
        }
        result = previous.flatMap { older in
            let total = DirectoryGrowth.compare(earlier: older, later: report)
            guard total != .differentScope, total != .unverified else { return nil }
            let details = DirectoryGrowth.compareDetails(earlier: older, later: report, limit: childLimit)
            return Result(total: total, childComparison: details?.directories, directComparison: details?.direct)
        }
        previous = report
    }

    public mutating func clear() {
        previous = nil
        result = nil
    }
}
