import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor
@Suite struct MaintenanceAuditPagePreviewTests {
    /// 无边框离屏挂载；不激活前台，不显示窗口。
    private func mountOffscreen<V: View>(_ view: V) -> (host: NSWindow, root: NSHostingView<V>) {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let host = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1000, height: 760),
            styleMask: [.borderless], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: view)
        root.frame = CGRect(x: 0, y: 0, width: 1000, height: 760)
        host.contentView = root
        root.layoutSubtreeIfNeeded()
        return (host, root)
    }

    @Test func previewShowsDeterministicSamplesWithoutReadingHost() {
        let page = MaintenanceAuditPage(preview: true)
        let launchd = page.shownLaunchdReport
        let saved = page.shownSavedWindowStateReport

        // 预览直接使用合成样例，不依赖宿主目录。
        #expect(launchd == MaintenanceAuditPage.sampleLaunchdReport)
        #expect(saved == MaintenanceAuditPage.sampleSavedWindowStateReport)
        #expect(launchd?.findings.isEmpty == false)
        #expect(saved?.candidates.isEmpty == false)
        #expect(launchd?.findings.allSatisfy { $0.programPath.hasPrefix("/示例") } == true)
        #expect(launchd?.incomplete.isEmpty == false)
        #expect(saved?.incomplete.isEmpty == false)

        let (host, _) = mountOffscreen(page)
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
        #expect(page.shownLaunchdReport == MaintenanceAuditPage.sampleLaunchdReport)
        #expect(page.shownSavedWindowStateReport == MaintenanceAuditPage.sampleSavedWindowStateReport)
    }

    @Test func livePageStartsEmptyAndDoesNotAutoScan() {
        let page = MaintenanceAuditPage(preview: false)
        #expect(page.shownLaunchdReport == nil)
        #expect(page.shownSavedWindowStateReport == nil)

        let (host, _) = mountOffscreen(page)
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
        // 未点击任何扫描按钮前，两个区块保持未检查状态。
        #expect(page.shownLaunchdReport == nil)
        #expect(page.shownSavedWindowStateReport == nil)
    }
}
