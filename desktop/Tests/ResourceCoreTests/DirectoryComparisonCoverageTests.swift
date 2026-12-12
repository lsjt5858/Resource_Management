import Foundation
@testable import ResourceCore

#if !MOLE_MEMORY_CHECK
import Testing
@Test func directoryComparisonCountsEvidenceIndependentlyOfRankingLimit() throws {
    try checkDirectoryComparisonCoverage()
}
#endif

func checkDirectoryComparisonCoverage() throws {
    enum Failure: Error { case zeroMatches, missingList, limited, ambiguous, stable }
    func report(_ rows: [(String, Int, String)]?) throws -> DiskReport {
        var payload: [String: Any] = ["path": "/fixture", "total_size": 40, "overview": false, "scan_status": "complete"]
        if let rows {
            payload["entries"] = rows.map { name, size, status in
                ["name": name, "path": "/fixture/" + name, "size": size, "is_dir": true, "scan_status": status] as [String: Any]
            }
        }
        return try JSONDecoder().decode(DiskReport.self, from: JSONSerialization.data(withJSONObject: payload))
    }
    var session = DirectoryComparisonSession()
    let initial = try report([("a", 2, "complete"), ("b", 2, "complete"), ("stable", 9, "complete")])
    let newer = try report([("a", 3, "complete"), ("b", 5, "complete"), ("stable", 9, "complete")])
    session.accept(initial, forSelectedPath: "/fixture")
    session.accept(newer, forSelectedPath: "/fixture", childLimit: 1)
    guard session.result?.childComparison?.comparableDirectories == 3,
          session.result?.childComparison?.increasingDirectories == 2,
          session.result?.childIncreases?.map(\.bytes) == [3] else { throw Failure.limited }
    let hidden = DirectoryGrowth.compareChildren(earlier: initial, later: newer, limit: 0)
    guard hidden?.increasingDirectories == 2, hidden?.largestIncreases.isEmpty == true else { throw Failure.limited }
    let unrelated = try report([("unrelated", 7, "complete"), ("a", 1, "partial")])
    guard DirectoryGrowth.compareChildren(earlier: newer, later: unrelated, limit: 5)?.comparableDirectories == 0 else { throw Failure.zeroMatches }
    let missing = try report(nil)
    guard DirectoryGrowth.compareChildren(earlier: initial, later: missing, limit: 5) == nil else { throw Failure.missingList }
    let duplicate = try report([("a", 5, "complete"), ("a", 0, "partial")])
    guard DirectoryGrowth.compareChildren(earlier: initial, later: duplicate, limit: 5)?.comparableDirectories == 0 else { throw Failure.ambiguous }
    let same = DirectoryGrowth.compareChildren(earlier: initial, later: initial, limit: 5)
    guard same?.comparableDirectories == 3, same?.increasingDirectories == 0, same?.largestIncreases.isEmpty == true else { throw Failure.stable }
}
