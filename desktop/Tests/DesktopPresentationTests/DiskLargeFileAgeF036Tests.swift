import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

// F036 · 大文件年龄标记页面契约。离屏解码 JSON 并渲染大文件表；旧格式（不携带
// 时间字段）与坏时间行保留但记为未知。不激活应用、不读取宿主目录、不触发打开/
// 访达动作。

private func fixtureReport() throws -> DiskReport {
    let json = """
    {
      "path": "/示例项目",
      "scan_status": "complete",
      "total_size": 524288,
      "total_files": 4,
      "entries": [],
      "large_files": [
        {"name": "旧归档.bin", "path": "/示例项目/旧归档.bin", "size": 262144,
         "last_access": "2023-01-01T00:00:00Z", "modified_at": "2023-06-01T00:00:00Z"},
        {"name": "近期产物.bin", "path": "/示例项目/近期产物.bin", "size": 131072,
         "last_access": "2026-12-10T00:00:00Z", "modified_at": "2026-12-10T00:00:00Z"},
        {"name": "无记录.bin", "path": "/示例项目/无记录.bin", "size": 65536},
        {"name": "坏时间.bin", "path": "/示例项目/坏时间.bin", "size": 65536,
         "last_access": "2023-01-01T00:00:00Z", "modified_at": "not-a-date"}
      ]
    }
    """
    return try JSONDecoder().decode(DiskReport.self, from: Data(json.utf8))
}

@Suite struct DiskLargeFileAgeF036Tests {

    @Test func largeFileRowsDecodeTimesAndClassifyAge() throws {
        let report = try fixtureReport()
        let rows = report.rankedLargeFiles
        #expect(rows.count == 4)

        let byName = Dictionary(uniqueKeysWithValues: rows.map { ($0.name, $0) })
        #expect(byName["旧归档.bin"]?.ageStatus() == .recordedOlderThan365Days)
        #expect(byName["近期产物.bin"]?.ageStatus() == .recent)
        #expect(byName["无记录.bin"]?.ageStatus() == .unknown)
        #expect(byName["坏时间.bin"]?.ageStatus() == .unknown)
    }

    @MainActor
    @Test func largeFilesTableRendersOffscreenWithoutActivatingOrAction() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        try #require(app.activationPolicy() == .prohibited && !app.isActive)

        let report = try fixtureReport()
        var picked: [URL] = []
        var revealed: [String] = []
        let page = DashboardDiskPage(
            preview: true,
            busy: false,
            report: report,
            directory: nil,
            onChooseDirectory: {},
            onRefresh: {},
            onStop: {},
            onPick: { picked.append($0) },
            onReveal: { path, _ in revealed.append(path) },
            showLargeFiles: .constant(true)
        )

        let frame = CGRect(x: 0, y: 0, width: 900, height: 700)
        let host = NSHostingView(rootView: page.frame(width: frame.width, height: frame.height))
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil }

        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))

        #expect(!window.isVisible && !app.isActive)
        #expect(picked.isEmpty && revealed.isEmpty)
    }
}
