import Foundation
import ResourceCore
import Testing

private func growthReport(_ path: String = "/fixture", _ size: Int64, _ coverage: String = "complete", overview: Bool? = false) throws -> DiskReport {
    var fields: [String: Any] = ["path": path, "scan_status": coverage, "total_size": size]
    fields["overview"] = overview
    let data = try JSONSerialization.data(withJSONObject: fields)
    return try JSONDecoder().decode(DiskReport.self, from: data)
}

private func growthReport(_ size: Int64, overview: Bool? = false) throws -> DiskReport {
    try growthReport("/fixture", size, overview: overview)
}

@Test func directoryGrowthComparesZeroAndLargestTotals() throws {
    let empty = try growthReport(0)
    let large = try growthReport(Int64.max)
    #expect(DirectoryGrowth.compare(earlier: empty, later: large) == .increased(bytes: UInt64(Int64.max)))
    #expect(DirectoryGrowth.compare(earlier: large, later: empty) == .decreased(bytes: UInt64(Int64.max)))
    #expect(DirectoryGrowth.compare(earlier: empty, later: empty) == .unchanged)
}

@Test(arguments: ["partial", "unavailable", "future", ""])
func directoryGrowthRefusesIncompleteEvidence(_ coverage: String) throws {
    let unknown = try growthReport("/fixture", 50, coverage)
    let current = try growthReport(10)
    #expect(DirectoryGrowth.compare(earlier: unknown, later: current) == .unverified)
    #expect(DirectoryGrowth.compare(earlier: current, later: unknown) == .unverified)
    #expect(DirectoryGrowth.compare(earlier: try growthReport(Int64.min), later: current) == .unverified)
}

@Test func directoryGrowthRejectsOverviewAndUnmarkedLegacyScope() throws {
    let explicit = try growthReport(10)
    for overview in [true, nil] as [Bool?] {
        let other = try growthReport(1, overview: overview)
        #expect(DirectoryGrowth.compare(earlier: other, later: explicit) == .differentScope)
        #expect(other.total_size == 1)
    }
}

@Test func directoryGrowthDoesNotInferPathAliasesOrUnspecifiedScope() throws {
    let current = try growthReport(10)
    for other in ["/other", "/fixture/", "fixture", "", "/fixture/..", "/fixture\0"] {
        #expect(DirectoryGrowth.compare(earlier: try growthReport(other, 10), later: current) == .differentScope)
    }
    let composed = try growthReport("/caf\u{e9}", 10)
    let decomposed = try growthReport("/cafe\u{301}", 10)
    #expect(DirectoryGrowth.compare(earlier: composed, later: decomposed) == .differentScope)
}
