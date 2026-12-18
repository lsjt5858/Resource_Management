import AppKit
import ResourceCore
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor
@Suite struct OptimizeTaskAuditViewTests {
    /// 无边框离屏挂载；不激活前台，不显示窗口。
    private func mountOffscreen<V: View>(_ view: V) -> (host: NSWindow, root: NSHostingView<V>) {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let host = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 1400),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        host.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: view)
        root.frame = CGRect(x: 0, y: 0, width: 900, height: 1400)
        host.contentView = root
        root.layoutSubtreeIfNeeded()
        return (host, root)
    }

    @Test func optimizeTaskViewsPreviewShowDeterministicSamplesWithoutReadingHost() {
        let quarantine = QuarantineHistoryView(preview: true)
        let spotlight = SpotlightRuleAuditView(preview: true)
        let brokenPrefs = BrokenPreferenceAuditView(preview: true)
        let sharedLists = SharedFileListAuditView(preview: true)

        #expect(quarantine.shownReport == QuarantineHistoryView.sampleReport)
        #expect(spotlight.shownReport == SpotlightRuleAuditView.sampleReport)
        #expect(brokenPrefs.shownReport == BrokenPreferenceAuditView.sampleReport)
        #expect(sharedLists.shownReport == SharedFileListAuditView.sampleReport)

        #expect(QuarantineHistoryView.sampleReport.state == .entries(3))
        #expect(QuarantineHistoryView.sampleReport.databasePath == QuarantineHistoryAudit.databaseRelativePath)

        #expect(SpotlightRuleAuditView.sampleReport.available == true)
        #expect(SpotlightRuleAuditView.sampleReport.candidateRules == ["dev.example.preview.gone"])
        #expect(SpotlightRuleAuditView.sampleReport.checkedRules == 5)

        #expect(BrokenPreferenceAuditView.sampleReport.candidates.isEmpty == false)
        #expect(BrokenPreferenceAuditView.sampleReport.candidates.allSatisfy { !$0.path.hasPrefix("/") } == true)
        #expect(BrokenPreferenceAuditView.sampleReport.incomplete.isEmpty == false)

        #expect(SharedFileListAuditView.sampleReport.candidates.isEmpty == false)
        #expect(SharedFileListAuditView.sampleReport.candidates.allSatisfy { !$0.path.hasPrefix("/") } == true)

        let (host, _) = mountOffscreen(VStack(spacing: 12) {
            quarantine; spotlight; brokenPrefs; sharedLists
        })
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
        #expect(quarantine.shownReport == QuarantineHistoryView.sampleReport)
        #expect(sharedLists.shownReport == SharedFileListAuditView.sampleReport)
    }

    @Test func optimizeTaskViewsLiveStartEmptyAndDoNotAutoScan() {
        let quarantine = QuarantineHistoryView(preview: false)
        let spotlight = SpotlightRuleAuditView(preview: false)
        let brokenPrefs = BrokenPreferenceAuditView(preview: false)
        let sharedLists = SharedFileListAuditView(preview: false)

        #expect(quarantine.shownReport == nil)
        #expect(spotlight.shownReport == nil)
        #expect(brokenPrefs.shownReport == nil)
        #expect(sharedLists.shownReport == nil)

        let (host, _) = mountOffscreen(VStack(spacing: 12) {
            quarantine; spotlight; brokenPrefs; sharedLists
        })
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
        // 挂载本身不启动检查、不读取宿主偏好设置、数据库或文件列表。
        #expect(quarantine.shownReport == nil)
        #expect(spotlight.shownReport == nil)
        #expect(brokenPrefs.shownReport == nil)
        #expect(sharedLists.shownReport == nil)
    }
}
