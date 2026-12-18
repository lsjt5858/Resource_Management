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

    @Test func optimizeTaskFollowupViewsPreviewShowDeterministicSamplesWithoutReadingHost() {
        let legacy = LegacyOverridesView(preview: true)
        let diskImages = MountedDiskImagesView(preview: true)
        let quickLook = QuickLookCacheView(preview: true)

        #expect(legacy.shownReport == LegacyOverridesView.sampleReport)
        #expect(diskImages.shownReport == MountedDiskImagesView.sampleReport)
        #expect(quickLook.shownReport == QuickLookCacheView.sampleReport)

        #expect(LegacyOverridesView.sampleReport.findings.count == 2)
        #expect(LegacyOverridesView.sampleReport.findings.allSatisfy { !$0.preferencePath.hasPrefix("/") })

        #expect(MountedDiskImagesView.sampleReport.available)
        #expect(MountedDiskImagesView.sampleReport.images.count == 2)
        #expect(MountedDiskImagesView.sampleReport.images.contains { $0.isDetachCandidate })
        #expect(MountedDiskImagesView.sampleReport.images.contains { $0.isSystemManaged })

        #expect(QuickLookCacheView.sampleReport.targets.map(\.role) == ["F150", "F151", "F151"])
        #expect(QuickLookCacheView.sampleReport.targets.contains { $0.logicalBytes == 0 } == false)
        #expect(QuickLookCacheView.sampleReport.incomplete.isEmpty == false)

        let (host, _) = mountOffscreen(VStack(spacing: 12) {
            legacy; diskImages; quickLook
        })
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
        #expect(legacy.shownReport == LegacyOverridesView.sampleReport)
        #expect(quickLook.shownReport == QuickLookCacheView.sampleReport)
    }

    @Test func optimizeTaskFollowupViewsLiveStartEmptyAndDoNotAutoScan() {
        let legacy = LegacyOverridesView(preview: false)
        let diskImages = MountedDiskImagesView(preview: false)
        let quickLook = QuickLookCacheView(preview: false)

        #expect(legacy.shownReport == nil)
        #expect(diskImages.shownReport == nil)
        #expect(quickLook.shownReport == nil)

        let (host, _) = mountOffscreen(VStack(spacing: 12) {
            legacy; diskImages; quickLook
        })
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
        #expect(legacy.shownReport == nil)
        #expect(diskImages.shownReport == nil)
        #expect(quickLook.shownReport == nil)
    }

    @Test func optimizeTaskStorageViewsPreviewShowDeterministicSamplesWithoutReadingHost() {
        let openWith = OpenWithRegistrationView(preview: true)
        let notifications = NotificationHistoryView(preview: true)
        let vacuum = DatabaseVacuumView(preview: true)

        #expect(openWith.shownReport == OpenWithRegistrationView.sampleReport)
        #expect(notifications.shownReport == NotificationHistoryView.sampleReport)
        #expect(vacuum.shownReport == DatabaseVacuumView.sampleReport)
        #expect(OpenWithRegistrationView.sampleReport.candidates.count == 1)
        #expect(OpenWithRegistrationView.sampleReport.candidates.allSatisfy { !$0.bundleID.hasPrefix("/") })
        #expect(NotificationHistoryView.sampleReport.state == .available(
            databaseBytes: UInt64(68 * 1024 * 1024),
            oldRecordCount: 12,
            overSizeThreshold: true
        ))
        #expect(NotificationHistoryView.sampleReport.databasePath.hasPrefix("Library/"))
        #expect(DatabaseVacuumView.sampleReport.entries.contains { $0.state == .vacuumCandidate })
        #expect(DatabaseVacuumView.sampleReport.entries.allSatisfy { !$0.path.hasPrefix("/") })

        let (host, _) = mountOffscreen(VStack(spacing: 12) {
            openWith; notifications; vacuum
        })
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
        #expect(openWith.shownReport == OpenWithRegistrationView.sampleReport)
        #expect(notifications.shownReport == NotificationHistoryView.sampleReport)
        #expect(vacuum.shownReport == DatabaseVacuumView.sampleReport)
    }

    @Test func optimizeTaskStorageViewsLiveStartEmptyAndDoNotAutoScan() {
        let openWith = OpenWithRegistrationView(preview: false)
        let notifications = NotificationHistoryView(preview: false)
        let vacuum = DatabaseVacuumView(preview: false)

        #expect(openWith.shownReport == nil)
        #expect(notifications.shownReport == nil)
        #expect(vacuum.shownReport == nil)

        let (host, _) = mountOffscreen(VStack(spacing: 12) {
            openWith; notifications; vacuum
        })
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
        #expect(openWith.shownReport == nil)
        #expect(notifications.shownReport == nil)
        #expect(vacuum.shownReport == nil)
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
