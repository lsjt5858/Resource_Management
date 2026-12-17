import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor
@Suite struct AIHistoryAndResidueViewTests {
    /// 无边框离屏挂载；不激活前台，不显示窗口。
    private func mountOffscreen<V: View>(_ view: V) -> (host: NSWindow, root: NSHostingView<V>) {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let host = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 760),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        host.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: view)
        root.frame = CGRect(x: 0, y: 0, width: 900, height: 760)
        host.contentView = root
        root.layoutSubtreeIfNeeded()
        return (host, root)
    }

    @Test func previewViewsShowFixedSamplesWithoutReadingHost() {
        let history = AIHistoryArchiveView(preview: true)
        let residue = AIUninstalledResidueView(preview: true)

        // 预览直接展示固定合成样例，不依赖宿主目录。
        #expect(history.shownReport == AIHistoryArchiveView.sampleReport)
        #expect(residue.shownReport == AIUninstalledResidueView.sampleReport)
        #expect(history.shownReport?.archives.isEmpty == false)
        #expect(history.shownReport?.checked == 5)
        #expect(residue.shownReport?.residues.isEmpty == false)
        #expect(residue.shownReport?.checkedTools == 6)
        #expect(history.shownReport?.archives.allSatisfy { !$0.path.hasPrefix("/") } == true)
        #expect(residue.shownReport?.residues.allSatisfy { !$0.dataPath.hasPrefix("/") } == true)
        #expect(AIHistoryArchiveView.sampleReport.archives.contains { $0.isPartial })
        #expect(AIUninstalledResidueView.sampleReport.residues.contains { $0.isPartial })

        let (historyHost, _) = mountOffscreen(history)
        defer { historyHost.contentView = nil }
        #expect(!historyHost.isVisible && !NSApp.isActive)
        #expect(history.shownReport == AIHistoryArchiveView.sampleReport)

        let (residueHost, _) = mountOffscreen(residue)
        defer { residueHost.contentView = nil }
        #expect(!residueHost.isVisible && !NSApp.isActive)
        #expect(residue.shownReport == AIUninstalledResidueView.sampleReport)
    }

    @Test func liveViewsStartUnscannedAndDoNotAutoScan() {
        let history = AIHistoryArchiveView(preview: false)
        let residue = AIUninstalledResidueView(preview: false)
        #expect(history.shownReport == nil)
        #expect(residue.shownReport == nil)

        let (historyHost, _) = mountOffscreen(history)
        let (residueHost, _) = mountOffscreen(residue)
        defer {
            historyHost.contentView = nil
            residueHost.contentView = nil
        }
        #expect(!historyHost.isVisible && !NSApp.isActive)
        #expect(!residueHost.isVisible && !NSApp.isActive)
        // 未点击任何检查按钮前保持未扫描状态，挂载本身不读盘。
        #expect(history.shownReport == nil)
        #expect(residue.shownReport == nil)
    }
}
