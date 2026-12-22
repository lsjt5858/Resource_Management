import AppKit
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

// F037 · 页面契约。分布入口由可选 previewShowDistribution 开启；默认关闭，
// 原有参数标签、类型与顺序不变。离屏渲染不激活应用、不读取宿主目录。

private func fixtureReport() -> DiskReport {
    let json = """
    {
      "path": "/示例项目",
      "scan_status": "complete",
      "total_size": 28672,
      "total_files": 3,
      "entries": [
        {"name": "构建产物", "path": "/示例项目/构建产物", "scan_status": "complete", "size": 24576, "is_dir": true},
        {"name": "主程序.swift", "path": "/示例项目/主程序.swift", "scan_status": "complete", "size": 2048, "is_dir": false},
        {"name": "缓存.log", "path": "/示例项目/缓存.log", "scan_status": "partial", "size": 1024, "is_dir": false},
        {"name": "受限目录", "path": "/示例项目/受限目录", "scan_status": "unavailable", "size": 0, "is_dir": true}
      ],
      "large_files": [
        {"name": "示例资源.bin", "path": "/示例项目/构建产物/示例资源.bin", "size": 16384}
      ]
    }
    """
    // 预览样例解码失败时返回 nil 报告，页面走空态分支，同样完成离屏契约。
    return try! JSONDecoder().decode(DiskReport.self, from: Data(json.utf8))
}

@Suite struct DiskDistributionPageTests {

    @MainActor @Test func distributionFlagSeedsInitialSelectionOnlyInPreview() {
        let report = fixtureReport()

        let off = DashboardDiskPage(
            preview: true, busy: false, report: report, directory: nil,
            onChooseDirectory: {}, onRefresh: {}, onStop: {},
            onPick: { _ in }, onReveal: { _, _ in },
            showLargeFiles: .constant(false)
        )
        #expect(off.previewShowDistribution == false)
        #expect(off.distributionIsSelected == false)

        let previewOn = DashboardDiskPage(
            preview: true, busy: false, report: report, directory: nil,
            onChooseDirectory: {}, onRefresh: {}, onStop: {},
            onPick: { _ in }, onReveal: { _, _ in },
            showLargeFiles: .constant(false),
            previewShowDistribution: true
        )
        #expect(previewOn.previewShowDistribution == true)
        #expect(previewOn.distributionIsSelected == true)

        // 生产环境即使传入标志，初始也不落在分布视图；三个 tab 仍同构可见。
        let production = DashboardDiskPage(
            preview: false, busy: false, report: report, directory: nil,
            onChooseDirectory: {}, onRefresh: {}, onStop: {},
            onPick: { _ in }, onReveal: { _, _ in },
            showLargeFiles: .constant(false),
            previewShowDistribution: true
        )
        #expect(production.distributionIsSelected == false)
    }

    @MainActor @Test func overviewAndScanStatesRenderWithoutHostActions() throws {
        let root = fixtureReport()
        func page(overview: Bool, busy: Bool) -> DashboardDiskPage {
            DashboardDiskPage(preview: true, busy: busy, report: busy ? nil : root, directory: nil,
                onChooseDirectory: { Issue.record("unexpected chooser") }, onRefresh: { Issue.record("unexpected refresh") },
                onStop: { Issue.record("unexpected cancellation") }, onPick: { _ in Issue.record("unexpected navigation") },
                onReveal: { _, _ in Issue.record("unexpected reveal") }, showLargeFiles: .constant(false),
                previewShowTreemap: overview, isOverview: overview)
        }
        let overview = page(overview: true, busy: false)
        #expect(overview.treemapIsSelected)
        let mode = URL(fileURLWithPath: "/example")
        let live = DashboardDiskPage(preview: false, busy: false, report: nil, directory: mode,
            onChooseDirectory: {}, onRefresh: {}, onStop: {}, onPick: { _ in }, onReveal: { _, _ in },
            showLargeFiles: .constant(false), isOverview: true)
        #expect(live.treemapIsSelected)
        var renders: [Data] = []
        for (name, view) in [("disk-overview", overview), ("disk-scanning", page(overview: false, busy: true))] {
            let renderer = ImageRenderer(content: view.frame(width: 1200, height: 680)
                .background(DashboardTheme.background(.disk)).environment(\.colorScheme, .dark))
            let image = try #require(renderer.cgImage)
            let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            renders.append(data)
            if let path = ProcessInfo.processInfo.environment["RESOURCE_PARITY_RENDER_DIR"] {
                try data.write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
            }
        }
        #expect(renders[0] != renders[1])
    }

    @MainActor @Test func pageRendersOffscreenWithoutActivatingOrHostRead() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        try #require(app.activationPolicy() == .prohibited && !app.isActive)

        let report = fixtureReport()
        for flag in [false, true] {
            let page = DashboardDiskPage(
                preview: true, busy: false, report: report, directory: nil,
                onChooseDirectory: {}, onRefresh: {}, onStop: {},
                onPick: { _ in }, onReveal: { _, _ in },
                showLargeFiles: .constant(false),
                previewShowDistribution: flag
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
            #expect(!window.isVisible && !NSApp.isActive)
            window.contentView = nil
        }
    }
}
