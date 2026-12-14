import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

#if DEBUG
@MainActor @Test func realDirectoryScanReportsSixFamiliesInMountedDistribution() async throws {
    guard let root = ProcessInfo.processInfo.environment["MOLE_BATCH_ANALYZE_ROOT"] else { return }
    let cli = ReadOnlyCLI(root: URL(fileURLWithPath: root))
    let dir = URL(fileURLWithPath: root).appendingPathComponent("f037-fixture-\(UUID())", isDirectory: true)
    let children = dir.appendingPathComponent("nested", isDirectory: true)
    try FileManager.default.createDirectory(at: children, withIntermediateDirectories: true)
    for (i, name) in ["model.gguf", "build.o", "clip.mp4", "sheet.bak", "setup.dmg", "plain.txt"].enumerated() {
        let file = dir.appendingPathComponent(name)
        try Data(repeating: UInt8(i+1), count: 8192 * (i+1)).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: file.path)
    }
    try Data([1,2,3]).write(to: children.appendingPathComponent("not-direct.gguf"))
    try Data().write(to: dir.appendingPathComponent("zero.txt"))
    let app = NSApplication.shared
    _ = app.setActivationPolicy(.prohibited)
    let defaults = try #require(UserDefaults(suiteName: "f037.acceptance.\(UUID())"))
    var dashboard = Dashboard(exclusionPreferences: CandidateExclusionPreferences(defaults: defaults), initialPage: .disk)
    dashboard.readOnlyCLIOverride = cli
    var mountedPage: DashboardDiskPage?
    var choose: ((URL) -> Void)?
    var enterDistribution: (() -> Void)?
    var distributionMounted = false
    dashboard.observeDisk = { page, finish in mountedPage = page; choose = finish }
    dashboard.observeDiskDistributionControl = { enterDistribution = $0 }
    dashboard.observeDiskDistribution = { distributionMounted = true }
    let frame = CGRect(x: 0, y: 0, width: 900, height: 1100)
    let host = NSHostingView(rootView: dashboard.defaultAppStorage(defaults).frame(width: frame.width, height: frame.height))
    let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.contentView = nil }
    func until(_ step: String, _ ready: () -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(15)
        while !ready() {
            host.layoutSubtreeIfNeeded()
            guard ContinuousClock.now < limit else {
                Issue.record("\(step); page=\(mountedPage != nil) busy=\(String(describing: mountedPage?.busy)) report=\(mountedPage?.report != nil) selected=\(String(describing: mountedPage?.distributionIsSelected))")
                throw CocoaError(.coderValueNotFound)
            }
            try await Task.sleep(for: .milliseconds(25))
        }
    }
    try await until("picker callback") { choose != nil }
    let finishPick: (URL) -> Void = try #require(choose)
    finishPick(dir)
    try await until("scan result") { mountedPage?.report != nil && mountedPage?.busy == false }
    let page = try #require(mountedPage)
    #expect(!page.preview && !page.distributionIsSelected)
    let enter: () -> Void = try #require(enterDistribution)
    enter()
    try await until("segmented control update") { distributionMounted }
    #expect(!window.isVisible && !app.isActive)
    let report = try #require(mountedPage?.report)
    #expect(report.scan_status == "complete")
    let entries = try #require(report.entries)
    #expect(entries.count == 8)
    #expect(!entries.contains { $0.name == "not-direct.gguf" })
    let distribution = DiskDistribution(entries: entries)
    let rows = DiskFileFamilySection(distribution: distribution).rows
    #expect(rows.count == 6)
    #expect(rows.map(\.count).reduce(0, +) == 7)
    #expect(rows.allSatisfy { $0.measured != "未能测量" && $0.incomplete == 0 })
    #expect(distribution.mtimeMeasuredCount >= 6)
    #expect(distribution.extensionGroups.contains { $0.extensionHint == "gguf" })
    #expect(distribution.sizeBuckets.map(\.count).reduce(0, +) == 8)
}
#endif

@MainActor @Test func fileFamilyPresentationDistinguishesZeroAndAnUnmeasuredLowerBound() throws {
    let json = """
       {"path":"/fixture","scan_status":"partial","total_size":8192,"entries":[
        {"name":"partial.gguf","path":"/fixture/partial.gguf","scan_status":"partial","size":8192,"is_dir":false},
        {"name":"unknown.dmg","path":"/fixture/unknown.dmg","scan_status":"unavailable","size":0,"is_dir":false},
        {"name":"empty.txt","path":"/fixture/empty.txt","scan_status":"complete","size":0,"is_dir":false}
       ]}
       """
    let report = try JSONDecoder().decode(DiskReport.self, from: Data(json.utf8))
    let distribution = DiskDistribution(entries: try #require(report.entries))
    let rows = Dictionary(uniqueKeysWithValues: DiskFileFamilySection(distribution: distribution).rows.map { ($0.family, $0) })
    #expect(rows[.model]?.measured == "未能测量" && rows[.model]?.incomplete == 1)
    #expect(rows[.image]?.measured == "未能测量" && rows[.image]?.incomplete == 1)
    #expect(rows[.other]?.measured == "0 B" && rows[.other]?.incomplete == 0)
}
