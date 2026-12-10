import Foundation
import Testing
@testable import ResourceCore

private func fixture() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("resource-review-\(UUID())")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    return dir
}

private func makeFolder(_ name: String, in root: URL) throws -> URL {
    let dir = root.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    return dir
}

@Test func largeFilesUseUpstreamSchemaAndSortByBytes() throws {
    let raw = #"{"path":"/project","scan_status":"partial","total_size":52,"entries":[],"large_files":[{"path":"/project/s","name":"s","size":5},{"path":"/project/z","name":"z","size":24},{"path":"/project/a","name":"a","size":24}]}"#
    let report = try JSONDecoder().decode(DiskReport.self, from: Data(raw.utf8))
    #expect(report.scan_status == "partial")
    #expect(report.rankedLargeFiles.map(\.name) == ["a", "z", "s"])
    #expect(report.total_files == nil)
}

@Test func revealRejectsMissingSiblingsAndExternalLinks() throws {
    let parent = try fixture(); defer { try? FileManager.default.removeItem(at: parent) }
    let root = try makeFolder("project", in: parent)
    let sibling = try makeFolder("project-backup", in: parent)
    let file = root.appendingPathComponent("文件.txt"), other = sibling.appendingPathComponent("outside.txt")
    try Data([1]).write(to: file); try Data([2]).write(to: other)
    let link = root.appendingPathComponent("alias")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
    let data = try JSONSerialization.data(withJSONObject: ["path": root.path, "scan_status": "complete", "total_size": 1])
    let report = try JSONDecoder().decode(DiskReport.self, from: data)
    #expect(report.revealURL(for: file.path)?.path == file.path)
    #expect(report.revealURL(for: other.path) == nil)
    #expect(report.revealURL(for: link.path) == nil)
    #expect(report.revealURL(for: root.appendingPathComponent("missing").path) == nil)
    #expect(report.revealURL(for: "relative") == nil)
}

@Test func appSizeSortConvertsUnitsAndLeavesUnknownLastBothWays() throws {
    let rows = [["beta", "1000MB"], ["alpha", "1.00GB"], ["k", "900KB"], ["a", "N/A (Steam-managed)"]].map {
        ["name": $0[0], "path": "/" + $0[0], "size": $0[1], "source": "App", "bundle_id": "", "uninstall_name": $0[0]]
    }
    let list = try JSONDecoder().decode([InstalledApp].self, from: JSONSerialization.data(withJSONObject: rows))
    #expect(AppOrdering.size.arrange(list, descending: false).map(\.name) == ["k", "alpha", "beta", "a"])
    #expect(AppOrdering.size.arrange(list, descending: true).map(\.name) == ["alpha", "beta", "k", "a"])
    #expect(AppOrdering.estimatedBytes("1.5 MB") == 1_500_000)
    #expect(AppOrdering.estimatedBytes("1MB+ unknown") == nil)
}

@Test func previewRequiresProjectMarkersAndDoesNotTouchFiles() async throws {
    let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
    let dependencies = try makeFolder("node_modules", in: root)
    let next = try makeFolder(".next", in: root)
    let pytest = try makeFolder(".pytest_cache", in: root)
    let handwritten = try makeFolder("build", in: root)
    let content = Data(repeating: 65, count: 16_384)
    for dir in [dependencies, next, pytest, handwritten] { try content.write(to: dir.appendingPathComponent("data")) }
    let noMarkers = try await CandidateScan.scan(root)
    #expect(noMarkers.complete && noMarkers.items.isEmpty)
    for name in ["package.json", "package-lock.json", "next.config.ts", "pyproject.toml"] { try Data().write(to: root.appendingPathComponent(name)) }
    let report = try await CandidateScan.scan(root)
    #expect(report.complete)
    #expect(report.items.map(\.category) == [.dependencies, .build, .testCache])
    #expect(report.items.allSatisfy { $0.complete && $0.measuredBytes >= 0 && !$0.reason.isEmpty })
    for dir in [dependencies, next, pytest, handwritten] { #expect(try Data(contentsOf: dir.appendingPathComponent("data")) == content) }
}

@Test func previewRejectsProtectedRootsAndDoesNotFollowCandidateLinks() async throws {
    let parent = try fixture(); defer { try? FileManager.default.removeItem(at: parent) }
    let root = try makeFolder("project", in: parent), outside = try makeFolder("outside", in: parent)
    let cloud = try makeFolder("CloudStorage", in: parent)
    let cache = try makeFolder(".pytest_cache", in: root)
    let secret = outside.appendingPathComponent("do-not-scan")
    try Data(repeating: 65, count: 8192).write(to: secret)
    for name in ["package.json", "package-lock.json", "pyproject.toml"] { try Data().write(to: root.appendingPathComponent(name)) }
    try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("node_modules"), withDestinationURL: outside)
    try FileManager.default.createSymbolicLink(at: cache.appendingPathComponent("outside-link"), withDestinationURL: outside)
    let linkedRoot = parent.appendingPathComponent("linked-root")
    try FileManager.default.createSymbolicLink(at: linkedRoot, withDestinationURL: root)
    for denied in [linkedRoot, cloud, URL(fileURLWithPath: "/"), FileManager.default.homeDirectoryForCurrentUser] {
        await #expect(throws: CandidateScan.ScanError.self) { try await CandidateScan.scan(denied) }
    }
    let report = try await CandidateScan.scan(root)
    #expect(!report.complete)
    #expect(report.items.count == 1)
    #expect(report.items.first?.category == .testCache)
    #expect(report.items.first?.measuredBytes == 0)
    #expect(try Data(contentsOf: secret).count == 8192)
}

@Test func realAnalyzerReturnsLargeFilesAndDecodesEmptyResult() async throws {
    guard let root = ProcessInfo.processInfo.environment["RESOURCE_LIVE_CHECKOUT"] else { return }
    let temp = try fixture(); defer { try? FileManager.default.removeItem(at: temp) }
    let cli = ReadOnlyCLI(root: URL(fileURLWithPath: root))
    let empty = try await cli.analyze(temp)
    #expect(empty.scan_status == "complete" && (empty.entries ?? []).isEmpty)
    let file = temp.appendingPathComponent("large.bin")
    try Data(repeating: 67, count: 2 * 1024 * 1024).write(to: file)
    let report = try await cli.analyze(temp)
    #expect(report.rankedLargeFiles.first?.name == file.lastPathComponent)
    #expect(report.revealURL(for: file.path)?.path == file.path)
}
