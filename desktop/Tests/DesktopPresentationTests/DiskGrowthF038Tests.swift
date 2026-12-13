import Foundation
import Testing
import ResourceCore
@testable import ResourceManagement

private func measuredReport(_ entries: String, coverage: String = "complete", path: String = "/fixture") throws -> DiskReport {
    try JSONDecoder().decode(DiskReport.self, from: Data("""
        {"path":"\(path)","scan_status":"\(coverage)","overview":false,"total_size":40,"entries":\(entries)}
        """.utf8))
}

@MainActor @Test func f038PublishedReportsCompareDirectFilesAndFoldersWithBothDirections() throws {
    var presentation = DiskReportPresentation()
    let first = try measuredReport(#"""
        [{"name":"Build","path":"/fixture/Build","scan_status":"complete","size":1,"is_dir":true},
         {"name":"main","path":"/fixture/main","scan_status":"complete","size":5,"is_dir":false},
         {"name":"removed","path":"/fixture/removed","scan_status":"complete","size":10,"is_dir":false},
         {"name":"changed","path":"/fixture/changed","scan_status":"complete","size":2,"is_dir":true},
         {"name":"partial","path":"/fixture/partial","scan_status":"partial","size":1,"is_dir":false}]
        """#)
    let second = try measuredReport(#"""
        [{"name":"Build","path":"/fixture/Build","scan_status":"complete","size":5,"is_dir":true},
         {"name":"main","path":"/fixture/main","scan_status":"complete","size":1,"is_dir":false},
         {"name":"added","path":"/fixture/added","scan_status":"complete","size":10,"is_dir":false},
         {"name":"changed","path":"/fixture/changed","scan_status":"complete","size":9,"is_dir":false},
         {"name":"partial","path":"/fixture/partial","scan_status":"complete","size":10,"is_dir":false}]
        """#)
    presentation.acceptScan(first, selectedPath: "/fixture")
    #expect(presentation.growth == nil)
    presentation.acceptScan(second, selectedPath: "/fixture")
    let growth = try #require(presentation.growth)
    #expect(growth.total == .unchanged)
    let rows = try #require(growth.directComparison)
    #expect(rows.comparableCount == 2)
    #expect(rows.increasingCount == 1)
    #expect(rows.decreasingCount == 1)
    #expect(rows.increases.map(\.path) == ["/fixture/Build"])
    #expect(rows.decreases.map(\.path) == ["/fixture/main"])
    #expect(rows.increases.map(\.bytes) == [4])
    #expect(rows.decreases.map(\.bytes) == [4])
}

@MainActor @Test func f038InvalidOrInterruptedScanBreaksThePairWithoutRemovingTheVisibleReport() throws {
    let complete = try measuredReport("[]")
    let partial = try measuredReport("[]", coverage: "partial")
    var presentation = DiskReportPresentation()
    presentation.acceptScan(complete, selectedPath: "/fixture")
    presentation.acceptScan(complete, selectedPath: "/fixture")
    #expect(presentation.growth?.directComparison?.comparableCount == 0)
    presentation.acceptScan(partial, selectedPath: "/fixture")
    presentation.acceptScan(complete, selectedPath: "/fixture")
    #expect(presentation.growth == nil)
    presentation.acceptScan(complete, selectedPath: "/fixture")
    presentation.clearGrowth()
    #expect(presentation.report?.scan_status == "complete")
    #expect(presentation.growth == nil)
    presentation.acceptScan(complete, selectedPath: "/fixture")
    presentation.acceptScan(complete, selectedPath: "/other")
    presentation.acceptScan(complete, selectedPath: "/fixture")
    #expect(presentation.growth == nil)
}
