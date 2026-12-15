import AppKit
import Darwin
import Foundation
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

// Explicit opt-in: run the newly built checkout's ReadOnlyCLI against two test-owned
// files. Do not synthesize a report or consult the day-to-day bin/analyze-go.
private let f036Root = ProcessInfo.processInfo.environment["MOLE_F036_BINARY_ROOT"]

@Suite struct DiskLargeFileRealFixtureF036Tests {
    @MainActor @Test(.enabled(if: f036Root != nil, "Requires an isolated freshly built bin/analyze-go"))
    func realLargeFilesReachMountedTable() async throws {
        let cli = ReadOnlyCLI(root: URL(fileURLWithPath: try #require(f036Root)))
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("f036-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        let now = Date()
        for (name, count, days) in [("old.bin", 3 << 20, 400), ("current.bin", 2 << 20, 1)] {
            let url = dir.appendingPathComponent(name)
            try Data(repeating: 1, count: count).write(to: url)
            let sec = time_t(now.addingTimeInterval(-Double(days) * 86_400).timeIntervalSince1970)
            var times = Array(repeating: timeval(tv_sec: sec, tv_usec: 0), count: 2)
            try #require(utimes(url.path, &times) == 0)
        }
        let report = try await cli.analyze(dir)
        try #require(report.scan_status == "complete")
        #expect(report.rankedLargeFiles.map(\.name) == ["old.bin", "current.bin"])
        #expect(report.rankedLargeFiles.map { $0.ageStatus(reference: now) } == [.recordedOlderThan365Days, .recent])
        let app = NSApplication.shared
        _ = app.setActivationPolicy(.prohibited)
        let page = DashboardDiskPage(preview: false, busy: false, report: report, directory: dir,
                                     onChooseDirectory: {}, onRefresh: {}, onStop: {},
                                     onPick: { _ in Issue.record("unexpected navigation") },
                                     onReveal: { _, _ in Issue.record("unexpected reveal") },
                                     showLargeFiles: .constant(true))
        let frame = CGRect(x: 0, y: 0, width: 1024, height: 700)
        let host = NSHostingView(rootView: page.frame(width: frame.width, height: frame.height))
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil }
        func table(_ node: NSView) -> NSTableView? {
            if let t = node as? NSTableView { return t }
            for child in node.subviews { if let t = table(child) { return t } }; return nil
        }
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            host.layoutSubtreeIfNeeded(); window.displayIfNeeded()
            if table(host)?.numberOfRows == 2 { break }
            try await Task.sleep(for: .milliseconds(30))
        } while ContinuousClock.now < deadline
        let rendered = try #require(table(host))
        #expect(rendered.numberOfRows == 2)
        #expect(rendered.tableColumns.contains { $0.title == "长期未用" })
        #expect(!window.isVisible && !app.isActive)
    }
}
