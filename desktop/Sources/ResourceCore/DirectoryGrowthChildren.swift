import Foundation

public extension DirectoryGrowth {
    struct ChildChange: Equatable, Sendable {
        public let path: String
        /// A change in bytes attributed by these two reports, not physical growth or reclaimable space.
        public let bytes: UInt64
    }

    /// Coverage of the child comparison, independent of the display limit. An empty
    /// ranking with zero matches is not evidence that the direct children were unchanged.
    struct ChildComparison: Equatable, Sendable {
        public let comparableDirectories: Int
        public let increasingDirectories: Int
        public let largestIncreases: [ChildChange]
    }

    struct DirectComparison: Equatable, Sendable {
        public let comparableCount: Int
        public let increasingCount: Int
        public let decreasingCount: Int
        public let increases: [ChildChange]
        public let decreases: [ChildChange]
    }

    /// Largest *positive* differences among matched, complete immediate directories.
    /// nil = reports or child lists cannot be compared; [] = no verified increase among matches.
    /// Unmatched, ambiguous, partial and type-changing paths are never interpreted as zero.
    static func largestChildIncreases(earlier: DiskReport, later: DiskReport, limit: Int) -> [ChildChange]? {
        compareChildren(earlier: earlier, later: later, limit: limit)?.largestIncreases
    }

    static func compareChildren(earlier: DiskReport, later: DiskReport, limit: Int) -> ChildComparison? {
        compareDetails(earlier: earlier, later: later, limit: limit)?.directories
    }

    /// Compares only paths with a complete measurement and the same reported
    /// type on both sides. An absent path or a type change provides no baseline.
    internal static func compareDetails(earlier: DiskReport, later: DiskReport, limit: Int)
        -> (directories: ChildComparison, direct: DirectComparison)? {
        switch compare(earlier: earlier, later: later) {
        case .differentScope, .unverified: return nil
        default: break
        }
        guard let old = earlier.entries, let new = later.entries else { return nil }
        let parent = Array(earlier.path.utf8)
        let prefix = parent.last == 47 ? parent : parent + [47]
        func indexed(_ entries: [DiskReport.Entry]) -> [Data: DiskReport.Entry] {
            var unique = [Data: DiskReport.Entry](), seen = Set<Data>()
            for row in entries {
                let bytes = row.path.utf8
                guard bytes.starts(with: prefix) else { continue }
                let tail = bytes.dropFirst(prefix.count)
                guard !tail.isEmpty, !tail.contains(47), !tail.contains(0), !tail.elementsEqual(".".utf8), !tail.elementsEqual("..".utf8) else { continue }
                let key = Data(bytes)
                guard seen.insert(key).inserted else { unique[key] = nil; continue }
                guard row.size >= 0, row.scan_status == "complete" else { continue }
                unique[key] = row
            }
            return unique
        }
        let before = indexed(old)
        var comparable = 0, comparableDirectories = 0
        var increases = [(change: ChildChange, isDirectory: Bool)]()
        var decreases = [ChildChange]()
        for (key, row) in indexed(new) {
            guard let prior = before[key], prior.is_dir == row.is_dir else { continue }
            comparable += 1
            if row.is_dir { comparableDirectories += 1 }
            if row.size > prior.size {
                increases.append((ChildChange(path: row.path, bytes: UInt64(row.size - prior.size)), row.is_dir))
            } else if row.size < prior.size {
                decreases.append(ChildChange(path: row.path, bytes: UInt64(prior.size - row.size)))
            }
        }
        func ranksBefore(_ a: ChildChange, _ b: ChildChange) -> Bool {
            a.bytes == b.bytes ? a.path.utf8.lexicographicallyPrecedes(b.path.utf8) : a.bytes > b.bytes
        }
        increases.sort { ranksBefore($0.change, $1.change) }
        decreases.sort(by: ranksBefore)
        let cap = max(0, limit)
        let directories = increases.filter(\.isDirectory)
        return (
            ChildComparison(comparableDirectories: comparableDirectories,
                            increasingDirectories: directories.count,
                            largestIncreases: directories.prefix(cap).map(\.change)),
            DirectComparison(comparableCount: comparable, increasingCount: increases.count,
                             decreasingCount: decreases.count, increases: increases.prefix(cap).map(\.change),
                             decreases: Array(decreases.prefix(cap)))
        )
    }
}
