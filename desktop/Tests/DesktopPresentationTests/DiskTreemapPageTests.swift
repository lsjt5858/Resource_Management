import AppKit
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

// F035 · 面积图页面契约。初始选择只由末位 previewShowTreemap 注入；生产环境
// 传入也不预选。离屏渲染不激活应用、不读取宿主目录，预览下目录瓦片不触发
// onPick 回调。

private func fixtureReport() -> DiskReport {
    let json = """
    {
      "path": "/示例项目",
      "scan_status": "complete",
      "total_size": 36864,
      "total_files": 4,
      "entries": [
        {"name": "构建产物", "path": "/示例项目/构建产物", "scan_status": "complete", "size": 24576, "is_dir": true},
        {"name": "主程序.swift", "path": "/示例项目/主程序.swift", "scan_status": "complete", "size": 10240, "is_dir": false},
        {"name": "缓存.log", "path": "/示例项目/缓存.log", "scan_status": "partial", "size": 1024, "is_dir": false},
        {"name": "空目录", "path": "/示例项目/空目录", "scan_status": "complete", "size": 0, "is_dir": true},
        {"name": "受限目录", "path": "/示例项目/受限目录", "scan_status": "unavailable", "size": 0, "is_dir": true}
      ]
    }
    """
    return try! JSONDecoder().decode(DiskReport.self, from: Data(json.utf8))
}

@Suite struct DiskTreemapPageTests {

    @MainActor @Test func treemapFlagSeedsInitialSelectionOnlyInPreview() {
        let report = fixtureReport()

        let off = DashboardDiskPage(
            preview: true, busy: false, report: report, directory: nil,
            onChooseDirectory: {}, onRefresh: {}, onStop: {},
            onPick: { _ in }, onReveal: { _, _ in },
            showLargeFiles: .constant(false)
        )
        #expect(off.previewShowTreemap == false)
        #expect(off.treemapIsSelected == false)

        let previewOn = DashboardDiskPage(
            preview: true, busy: false, report: report, directory: nil,
            onChooseDirectory: {}, onRefresh: {}, onStop: {},
            onPick: { _ in }, onReveal: { _, _ in },
            showLargeFiles: .constant(false),
            previewShowTreemap: true
        )
        #expect(previewOn.previewShowTreemap == true)
        #expect(previewOn.treemapIsSelected == true)

        // 生产环境即使传入标志，初始也不落在面积图视图。
        let production = DashboardDiskPage(
            preview: false, busy: false, report: report, directory: nil,
            onChooseDirectory: {}, onRefresh: {}, onStop: {},
            onPick: { _ in }, onReveal: { _, _ in },
            showLargeFiles: .constant(false),
            previewShowTreemap: true
        )
        #expect(production.treemapIsSelected == false)
    }

    @MainActor @Test func directChildGuardRejectsRelativeTraversalExternalAndDescendantPaths() {
        let report = fixtureReport()

        // 相对地址不允许进入。
        #expect(DashboardDiskPage.safeDirectChildURL(path: "relative/dir", report: report) == nil)
        // 含 `..` 穿越分量的路径不允许进入。
        #expect(DashboardDiskPage.safeDirectChildURL(path: "/示例项目/../etc", report: report) == nil)
        // 不在当前报告直接条目中的外部绝对路径不允许进入。
        #expect(DashboardDiskPage.safeDirectChildURL(path: "/other/outside", report: report) == nil)
        // 直接条目是文件而不是目录：拒绝。
        #expect(DashboardDiskPage.safeDirectChildURL(path: "/示例项目/主程序.swift", report: report) == nil)
        // 报告内直接目录但磁盘不存在：revealURL 存在性复核返回 nil，不触发回调。
        #expect(DashboardDiskPage.safeDirectChildURL(path: "/示例项目/构建产物", report: report) == nil)

        // 后代目录即使被恶意放进条目清单，词法父目录不等于报告根，也必须拒绝。
        let descendantJSON = """
        {
          "path": "/示例项目",
          "scan_status": "complete",
          "total_size": 100,
          "entries": [
            {"name": "inner", "path": "/示例项目/构建产物/inner", "scan_status": "complete", "size": 100, "is_dir": true}
          ]
        }
        """
        let descendantReport = try! JSONDecoder().decode(DiskReport.self, from: Data(descendantJSON.utf8))
        #expect(DashboardDiskPage.safeDirectChildURL(path: "/示例项目/构建产物/inner", report: descendantReport) == nil)
    }

    @MainActor @Test func existingDirectDirectoryIsAcceptedButResolvedNestedTargetIsNot() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let child = root.appendingPathComponent("child")
        try fm.createDirectory(at: child.appendingPathComponent("nested"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let alias = root.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: child.appendingPathComponent("nested"))
        let rows = [child, alias].map { ["name": $0.lastPathComponent, "path": $0.path, "scan_status": "complete", "size": 1, "is_dir": true] }
        let data = try JSONSerialization.data(withJSONObject: ["path": root.path, "scan_status": "complete", "total_size": 2, "entries": rows])
        let report = try JSONDecoder().decode(DiskReport.self, from: data)
        #expect(DashboardDiskPage.safeDirectChildURL(path: child.path, report: report)?.path == child.resolvingSymlinksInPath().path)
        #expect(DashboardDiskPage.safeDirectChildURL(path: alias.path, report: report) == nil)
    }

    @MainActor @Test func directoryReplacedBySiblingLinkRequiresReportThatMeasuredTheLink() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let child = root.appendingPathComponent("目录 →")
        let sibling = root.appendingPathComponent("同层目录")
        try fm.createDirectory(at: child, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: sibling, withIntermediateDirectories: false)

        func report(name: String) throws -> DiskReport {
            let rows = [["name": name, "path": child.path, "scan_status": "complete", "size": 1, "is_dir": true] as [String: Any]]
            let data = try JSONSerialization.data(withJSONObject: ["path": root.path, "scan_status": "complete", "total_size": 1, "entries": rows])
            return try JSONDecoder().decode(DiskReport.self, from: data)
        }

        let before = try report(name: child.lastPathComponent)
        #expect(DashboardDiskPage.safeDirectChildURL(path: child.path, report: before)?.path == child.resolvingSymlinksInPath().path)

        try fm.moveItem(at: child, to: root.appendingPathComponent("moved"))
        try fm.createSymbolicLink(at: child, withDestinationURL: sibling)
        let after = try report(name: child.lastPathComponent + " →")

        #expect(DashboardDiskPage.safeDirectChildURL(path: child.path, report: before) == nil)
        #expect(DashboardDiskPage.safeDirectChildURL(path: child.path, report: after)?.path == sibling.resolvingSymlinksInPath().path)
    }

    @MainActor @Test func overviewAllowsListedNestedDirectoryAndRejectsUnlistedOrLinkedEntries() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let home = root.appendingPathComponent("home")
        let nested = home.appendingPathComponent("Library")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let link = home.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: link, withDestinationURL: nested)
        let entries: [[String: Any]] = [
            ["name": "User Library", "path": nested.path, "scan_status": "complete", "size": 1, "is_dir": true],
            ["name": "Alias", "path": link.path, "scan_status": "complete", "size": 1, "is_dir": true]
        ]
        let data = try JSONSerialization.data(withJSONObject: [
            "path": "/", "overview": true, "scan_status": "complete", "total_size": 2, "entries": entries
        ])
        let report = try JSONDecoder().decode(DiskReport.self, from: data)
        #expect(DashboardDiskPage.safeDirectChildURL(path: nested.path, report: report)?.path == nested.resolvingSymlinksInPath().path)
        #expect(DashboardDiskPage.safeDirectChildURL(path: link.path, report: report) == nil)
        #expect(DashboardDiskPage.safeDirectChildURL(path: home.path, report: report) == nil)
    }

    @MainActor @Test func previewRenderDoesNotInvokePickCallback() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        try #require(app.activationPolicy() == .prohibited && !app.isActive)

        var pickCount = 0
        let report = fixtureReport()
        let page = DashboardDiskPage(
            preview: true, busy: false, report: report, directory: nil,
            onChooseDirectory: {}, onRefresh: {}, onStop: {},
            onPick: { _ in pickCount += 1 }, onReveal: { _, _ in },
            showLargeFiles: .constant(false),
            previewShowTreemap: true
        )
        let host = NSHostingView(rootView: page.frame(width: 900, height: 600))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))

        #expect(pickCount == 0)
        #expect(!window.isVisible && !NSApp.isActive)
        window.contentView = nil
    }
}
