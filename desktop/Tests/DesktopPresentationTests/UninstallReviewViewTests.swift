import AppKit
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor
@Suite struct UninstallReviewViewTests {
    /// 无边框离屏挂载；不激活前台，不显示窗口，不触发真实扫描。
    private func mountOffscreen<V: View>(_ view: V) -> (host: NSWindow, root: NSHostingView<V>) {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let host = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 1200),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        host.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: view)
        root.frame = CGRect(x: 0, y: 0, width: 900, height: 1200)
        host.contentView = root
        root.layoutSubtreeIfNeeded()
        return (host, root)
    }

    @Test func uninstallReviewPreviewShowsDeterministicSamplesWithoutReadingHost() {
        let view = UninstallReviewPage(preview: true, apps: [])
        #expect(view.shownSourceReport == UninstallReviewPage.sampleSourceReport)
        #expect(view.shownCopyReport == UninstallReviewPage.sampleCopyReport)
        #expect(view.shownRemnantReport == UninstallReviewPage.sampleRemnantReport)
        #expect(view.shownChangeReport == UninstallReviewPage.sampleChangeReport)
        #expect(view.shownBrowserReport == UninstallReviewPage.sampleBrowserReport)
        #expect(view.shownConfigReport == UninstallReviewPage.sampleConfigReport)
        #expect(view.shownTrashReport == UninstallReviewPage.sampleTrashReport)

        let source = UninstallReviewPage.sampleSourceReport
        #expect(source.entries.contains { $0.source == .appStore })
        #expect(source.entries.contains { $0.source == .homebrewCask(token: "example-terminal") })
        #expect(source.entries.contains { $0.source == .conflict })
        #expect(source.entries.contains { $0.source == .unverified })
        #expect(source.entries.contains { $0.source == .unreadable })
        #expect(AppInstallSourceAudit.limitations.count == 2)

        let copy = UninstallReviewPage.sampleCopyReport
        #expect(copy.duplicates.count == 1)
        #expect(copy.duplicates.first?.copies.count == 2)
        #expect(copy.sharedContainers.scanned)
        #expect(copy.sharedContainers.possibleMatches == ["group.com.example.notes.shared"])
        #expect(AppCopyProtectionAudit.retentionNote.contains("保留"))

        let remnant = UninstallReviewPage.sampleRemnantReport
        #expect(remnant.autoMatches.count == 2)
        #expect(remnant.needsConfirmation.count == 1)
        #expect(remnant.findings.allSatisfy { !$0.path.hasPrefix("/") && !$0.id.hasPrefix("/") })
        #expect(remnant.incomplete.contains { $0.contains("符号链接") })

        let change = UninstallReviewPage.sampleChangeReport
        #expect(change.change == .changed("版本已变化：1.4.0 → 1.5.0"))
        #expect(change.running == .inUse("本次在当前用户可见进程中检测到打开项"))
        #expect(change.baselineRecordedNow == false)
        #expect(change.baseline != nil && change.current != nil)
        #expect(change.checkedAt == UninstallReviewPage.sampleNow)
        #expect(change.recheckAdvice.contains("重新"))

        #expect(UninstallReviewPage.sampleApps.count == 3)

        let browser = UninstallReviewPage.sampleBrowserReport
        #expect(browser.browsers.count == 2)
        #expect(browser.browsers[0].profiles.map(\.kind) == [.personal, .shared, .system, .unverified])
        #expect(browser.browsers[0].profiles.contains { !$0.sensitivity.isEmpty })
        #expect(browser.browsers[0].profiles.allSatisfy { !$0.path.hasPrefix("/") })
        #expect(BrowserProfileAudit.limitations.contains { $0.contains("Safari") })

        let config = UninstallReviewPage.sampleConfigReport
        #expect(config.references.map(\.kind) == [.appPath, .bundleID, .appName])
        #expect(config.references.allSatisfy { !$0.configPath.hasPrefix("/") })
        #expect(config.checkedFiles.isEmpty == false)
        #expect(config.incomplete.contains { $0.contains("符号链接") })

        let trash = UninstallReviewPage.sampleTrashReport
        #expect(trash.trashScanned)
        #expect(trash.apps.map(\.name) == ["示例笔记.app", "旧应用.app"])
        #expect(trash.apps.first?.status == .readable)
        #expect(trash.apps.last?.status == .unverifiable("无法读取应用包 Info.plist"))
        #expect(trash.apps.allSatisfy { !$0.path.hasPrefix("/") })

        let (host, _) = mountOffscreen(view)
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
        #expect(view.shownSourceReport == UninstallReviewPage.sampleSourceReport)
        #expect(view.shownChangeReport == UninstallReviewPage.sampleChangeReport)
        #expect(view.shownBrowserReport == UninstallReviewPage.sampleBrowserReport)
        #expect(view.shownConfigReport == UninstallReviewPage.sampleConfigReport)
        #expect(view.shownTrashReport == UninstallReviewPage.sampleTrashReport)
    }

    @Test func uninstallReviewLiveViewStartsEmptyAndDoesNotAutoScan() {
        let view = UninstallReviewPage(preview: false, apps: UninstallReviewPage.sampleApps)
        #expect(view.shownSourceReport == nil)
        #expect(view.shownCopyReport == nil)
        #expect(view.shownRemnantReport == nil)
        #expect(view.shownChangeReport == nil)
        #expect(view.shownBrowserReport == nil)
        #expect(view.shownConfigReport == nil)
        #expect(view.shownTrashReport == nil)

        let (host, _) = mountOffscreen(view)
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
        // 挂载本身不启动任何检查、不读取宿主目录或应用包。
        #expect(view.shownSourceReport == nil)
        #expect(view.shownCopyReport == nil)
        #expect(view.shownRemnantReport == nil)
        #expect(view.shownChangeReport == nil)
        #expect(view.shownBrowserReport == nil)
        #expect(view.shownConfigReport == nil)
        #expect(view.shownTrashReport == nil)

        let empty = UninstallReviewPage(preview: false, apps: [])
        #expect(empty.shownSourceReport == nil)
        #expect(empty.shownChangeReport == nil)
        #expect(empty.shownBrowserReport == nil)
        #expect(empty.shownConfigReport == nil)
        #expect(empty.shownTrashReport == nil)
    }
}
