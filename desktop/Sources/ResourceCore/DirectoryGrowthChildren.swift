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

    /// Largest *positive* differences among matched, complete immediate directories.
    /// nil = reports or child lists cannot be compared; [] = no verified increase among matches.
    /// Unmatched, ambiguous, partial and type-changing paths are never interpreted as zero.
    static func largestChildIncreases(earlier: DiskReport, later: DiskReport, limit: Int) -> [ChildChange]? {
        compareChildren(earlier: earlier, later: later, limit: limit)?.largestIncreases
    }

    static func compareChildren(earlier: DiskReport, later: DiskReport, limit: Int) -> ChildComparison? {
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
                guard row.is_dir, row.size >= 0, row.scan_status == "complete" else { continue }
                unique[key] = row
            }
            return unique
        }
        let before = indexed(old)
        var comparable = 0
        let changes = indexed(new).compactMap { key, row -> ChildChange? in
            guard let prior = before[key] else { return nil }
            comparable += 1
            guard row.size > prior.size else { return nil }
            return ChildChange(path: row.path, bytes: UInt64(row.size - prior.size))
        }.sorted { $0.bytes == $1.bytes ? $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) : $0.bytes > $1.bytes }
        return ChildComparison(
            comparableDirectories: comparable, increasingDirectories: changes.count,
            largestIncreases: Array(changes.prefix(max(0, limit)))
        )
    }
}
