import AppKit
import Foundation
import Testing
import ResourceCore
@testable import ResourceManagement

@MainActor @Test func f056CopiesOnlyTheReportItShowsAndNeverCopiesAnAbsentSnapshot() throws {
    let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(#"""
        {"health_score":46,"health_score_msg":"private-host",
         "memory":{"total":4096,"used":0,"pressure":"warn","swap_available":true,"swap_used":0,"swap_total":0},
         "disks":[{"mount":"/","device":"private-device","used":50,"total":50},
                  {"mount":"/Users/private-path","device":"private-serial","used":9,"total":11}],
         "health_explanation":{"score":46,"message":"private-host","factors":[
           {"kind":"cpu","state":"available","severity":"warn","deduction":4,"issue":"private-process"},
           {"kind":"disk_io","state":"unavailable","severity":"danger","deduction":0}
         ]}}
        """#.utf8))
    let board = NSPasteboard(name: NSPasteboard.Name(rawValue: "f056-test.\(UUID())"))
    defer { board.releaseGlobally() }
    _ = board.clearContents()
    try #require(board.setString("untouched", forType: .string))
    let missing = DiagnosticsPage(snapshot: nil, preview: false, navigate: { _ in })
    #expect(!missing.copyReport(to: board))
    #expect(board.string(forType: .string) == "untouched")
    let page = DiagnosticsPage(snapshot: snapshot, preview: false, navigate: { _ in })
    try #require(page.copyReport(to: board))
    let text = try #require(page.reportText)
    #expect(board.string(forType: .string) == text)
    #expect(text.contains("内存压力：偏高"))
    #expect(text.contains("根卷报告余量：0 B"))
    #expect(text.contains("已核验评分提示：1 项"))
    #expect(!text.contains("private-"))
    let before = board.changeCount
    #expect(!DiagnosticsPage(snapshot: snapshot, preview: true, navigate: { _ in }).copyReport(to: board))
    #expect(board.changeCount == before)
}

@MainActor @Test func f056FindsOnlyAnExistingRegularOperationsLogUnderTheGivenHome() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let folder = home.appendingPathComponent("Library/Logs/mole", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let log = folder.appendingPathComponent("operations.log")
    #expect(DiagnosticsPage.operationsLog(in: home) == nil)
    let unrelated = home.appendingPathComponent("unrelated.txt")
    try Data("private".utf8).write(to: unrelated)
    try FileManager.default.createSymbolicLink(at: log, withDestinationURL: unrelated)
    #expect(DiagnosticsPage.operationsLog(in: home) == nil)
    try FileManager.default.removeItem(at: log)
    try Data().write(to: log)
    #expect(DiagnosticsPage.operationsLog(in: home)?.resolvingSymlinksInPath() == log.resolvingSymlinksInPath())
}

@MainActor @Test func f056CopiesAnActualStatusSnapshotThroughTheWhitelist() async throws {
    guard let path = ProcessInfo.processInfo.environment["RESOURCE_STATUS_CHECKOUT"] else { return }
    let snapshot = try await ReadOnlyCLI(root: URL(fileURLWithPath: path)).status()
    let board = NSPasteboard(name: NSPasteboard.Name(rawValue: "f056-live.\(UUID())"))
    defer { board.releaseGlobally() }
    let page = DiagnosticsPage(snapshot: snapshot, preview: false, navigate: { _ in })
    let model = DoctorReport(snapshot: snapshot)
    try #require(model.score != nil)
    try #require(page.copyReport(to: board))
    #expect(board.string(forType: .string) == page.reportText)
    let keys = try #require(JSONSerialization.jsonObject(with: model.jsonData()) as? [String: Any]).keys
    let allowedKeys = ["schemaVersion", "score", "memoryBytes", "swapBytes", "memoryPressure",
                       "rootVolumeRemainingBytes", "verifiedScoreFindings"]
    #expect(Set(keys).isSubset(of: Set(allowedKeys)))
}
