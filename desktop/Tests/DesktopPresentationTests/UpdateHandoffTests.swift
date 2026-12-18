import AppKit
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor
private final class MockUpdateURLOpener: UpdateURLOpening {
    var result = true
    var opened: [URL] = []

    func open(_ url: URL) -> Bool {
        opened.append(url)
        return result
    }
}

@MainActor
@Suite struct UpdateHandoffTests {
    @Test func updateHandoffOpensAppStoreUpdatesPageAndReportsFailure() {
        let opener = MockUpdateURLOpener()
        let controller = UpdateHandoffController(opener: opener)
        #expect(controller.lastMessage == nil)

        #expect(controller.openAppStoreUpdates())
        #expect(opener.opened == [URL(string: "macappstore://showUpdatesPage")!])
        #expect(controller.lastMessage?.contains("不会自动下载或安装") == true)

        opener.result = false
        #expect(controller.openAppStoreUpdates() == false)
        #expect(opener.opened.count == 2)
        #expect(controller.lastMessage?.contains("手动打开 App Store") == true)
        controller.clearMessage()
        #expect(controller.lastMessage == nil)
    }

    @Test func appStoreUpdatePreviewRendersOffscreenWithoutOpeningStore() {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let opener = MockUpdateURLOpener()
        let handoff = UpdateHandoffController(opener: opener)
        let page = AppStoreUpdatePage(preview: true, scenario: .result, handoff: handoff)
        let host = NSHostingView(rootView: page.frame(width: 960, height: 760))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 960, height: 760),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        defer { window.contentView = nil }
        #expect(!window.isVisible && !NSApp.isActive)
        #expect(opener.opened.isEmpty)
        #expect(handoff.lastMessage == nil)
    }

    @Test func appStoreUpdatePreviewSampleStillHasUpdateAvailable() {
        let page = AppStoreUpdatePage(preview: true, scenario: .result)
        guard case .updateAvailable = page.sample else {
            Issue.record("预览 result 应仍展示可更新样例")
            return
        }
        #expect(page.sample == page.displayedOutcome)
    }
}
