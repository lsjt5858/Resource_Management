import Foundation

/// A bounded explanation of parent PIDs observed in one CPU ranking.
package struct ProcessOriginF052: Equatable {
    private static let ancestorLimit = 3

    package struct Ancestor: Equatable {
        package let pid: Int
        package let name: String?
    }

    package enum End: Equatable, Sendable {
        case staleSample, unverifiedSample, ambiguousProcess, parentUnavailable
        case outsideRanking(Int), ambiguousParent(Int), cycle, depthLimit, recordedZero
    }

    package let parentPID: Int?
    package let ancestors: [Ancestor]
    package let end: End

    package struct Selection: Equatable {
        private let scopeID: UUID
        private let rowIndex: Int

        package init(ranking: ProcessRanking, rowIndex: Int) {
            scopeID = ranking.originScopeID
            self.rowIndex = rowIndex
        }

        package func visibleIndex(in ranking: ProcessRanking?, among indices: [Int]) -> Int? {
            guard ranking?.originScopeID == scopeID, indices.contains(rowIndex) else { return nil }
            return rowIndex
        }
    }

    package init?(ranking: ProcessRanking, rowIndex: Int) {
        guard let rows = ranking.rows,
              rows.prefix(ProcessRanking.displayLimit).indices.contains(rowIndex) else { return nil }
        guard ranking.freshness != .stale else {
            self.init(end: .staleSample)
            return
        }
        guard ranking.freshness == .fresh, ranking.collectedAt != nil else {
            self.init(end: .unverifiedSample)
            return
        }

        let row = rows[rowIndex]
        // The display cap limits attribution; an extra row can still disprove
        // uniqueness if malformed input contains more than the normal five.
        guard rows.firstIndex(where: { $0.pid == row.pid }) == rowIndex,
              rows.lastIndex(where: { $0.pid == row.pid }) == rowIndex else {
            self.init(end: .ambiguousProcess)
            return
        }

        var current = row
        var seen: Set<Int> = [row.pid]
        var chain: [Ancestor] = []
        let end: End
        while true {
            guard let pid = current.parentPID else {
                end = .parentUnavailable
                break
            }
            if pid == 0 {
                end = .recordedZero
                break
            }
            guard seen.insert(pid).inserted else {
                end = .cycle
                break
            }
            guard chain.count < Self.ancestorLimit else {
                end = .depthLimit
                break
            }
            guard let index = rows.firstIndex(where: { $0.pid == pid }),
                  index < ProcessRanking.displayLimit else {
                end = .outsideRanking(pid)
                break
            }
            guard rows.lastIndex(where: { $0.pid == pid }) == index else {
                end = .ambiguousParent(pid)
                break
            }
            current = rows[index]
            chain.append(Ancestor(pid: pid, name: current.name))
        }
        self.init(parentPID: row.parentPID, ancestors: chain, end: end)
    }

    private init(parentPID: Int? = nil, ancestors: [Ancestor] = [], end: End) {
        self.parentPID = parentPID
        self.ancestors = ancestors
        self.end = end
    }
}

extension ProcessRanking {
    package func displayedIndices(matching query: String) -> [Int] {
        guard let displayed = rows?.prefix(Self.displayLimit), let matches = rows(matching: query) else { return [] }
        return displayed.indices.filter { matches.contains(displayed[$0]) }
    }
}
