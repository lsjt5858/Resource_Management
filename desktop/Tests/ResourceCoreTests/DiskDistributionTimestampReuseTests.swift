import Foundation
@testable import ResourceCore

#if !MOLE_MEMORY_CHECK
import Testing
@Test func repeatedMixedTimestampsDoNotChangeClassification() throws {
    try checkDiskDistributionTimestamps()
}
#endif

func checkDiskDistributionTimestamps() throws {
    enum Failure: Error { case classification, timeZone, fractionalSeconds }
    let reference = Date(timeIntervalSince1970: 1_735_776_000)
    let rows = try JSONDecoder().decode([DiskReport.Entry].self, from: Data(#"""
    [
      {"name":"a","path":"/fixture/a","is_dir":false,"size":1,"scan_status":"complete","modified_at":"2025-01-01T00:00:00Z"},
      {"name":"b","path":"/fixture/b","is_dir":false,"size":1,"scan_status":"complete","modified_at":"2025-01-01T01:00:00.125+01:00"},
      {"name":"c","path":"/fixture/c","is_dir":false,"size":1,"scan_status":"complete","modified_at":"invalid"},
      {"name":"d","path":"/fixture/d","is_dir":false,"size":1,"scan_status":"complete","modified_at":"2025-01-01T00:00:00Z"},
      {"name":"e","path":"/fixture/e","is_dir":false,"size":1,"scan_status":"complete","modified_at":"2025-01-03T00:00:00Z"},
      {"name":"f","path":"/fixture/f","is_dir":false,"size":1,"scan_status":"partial","modified_at":"2025-01-01T00:00:00Z"},
      {"name":"g","path":"/fixture/g","is_dir":false,"size":1,"scan_status":"complete"}
    ]
    """#.utf8))
    for report in [DiskDistribution(entries: rows, referenceDate: reference),
                   DiskDistribution(entries: Array(rows.reversed()), referenceDate: reference)] {
        let byName = Dictionary(uniqueKeysWithValues: report.complete.map { ($0.name, $0.mtimeStatus) })
        guard report.mtimeBuckets.map(\.count) == [3, 0, 0, 0, 1, 1, 2], report.mtimeCollected,
              case .measured(let first) = byName["a"], case .measured(let second) = byName["b"],
              case .unparseable("invalid") = byName["c"], case .measured(let repeated) = byName["d"],
              case .missing = report.partial.first?.mtimeStatus else { throw Failure.classification }
        guard first == reference.addingTimeInterval(-86_400), repeated == first else { throw Failure.timeZone }
        guard second.timeIntervalSince(first) == 0.125 else { throw Failure.fractionalSeconds }
    }
}
