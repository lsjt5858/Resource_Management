import AppKit
import ResourceCore
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor
private final class MockCleanScreenPresenter: CleanScreenOverlayPresenting {
    var showCount = 0
    var hideCount = 0
    var shouldSucceed = true
    var lastHint: String?
    var storedOnExit: (() -> Void)?

    func showOverlay(hint: String, onExit: @escaping () -> Void) -> Bool {
        showCount += 1
        lastHint = hint
        guard shouldSucceed else { return false }
        storedOnExit = onExit
        return true
    }

    func hideOverlay() {
        hideCount += 1
    }

    func triggerExit() {
        storedOnExit?()
    }
}

@MainActor
private final class MockCleanScreenKeyBlocker: CleanScreenKeyBlocking {
    var startCount = 0
    var stopCount = 0
    var shouldSucceed = true

    func startBlockingSpecialKeys() -> Bool {
        startCount += 1
        return shouldSucceed
    }

    func stopBlockingSpecialKeys() {
        stopCount += 1
    }
}

@MainActor
@Suite struct CleanScreenControllerTests {
    @Test func cleanScreenStartsTimedShowsOverlayAndExitsByTimer() {
        let presenter = MockCleanScreenPresenter()
        let blocker = MockCleanScreenKeyBlocker()
        let controller = CleanScreenController(
            presenter: presenter,
            keyBlocker: blocker,
            accessibilityTrusted: { true },
            autoTicking: false
        )
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        #expect(controller.start(durationSeconds: 60, now: start))
        #expect(controller.state.isActive)
        #expect(controller.state.endsAt == start.addingTimeInterval(60))
        #expect(presenter.showCount == 1)
        #expect(presenter.lastHint?.contains("1 分钟") == true)
        #expect(blocker.startCount == 1)
        #expect(controller.isBlockingSpecialKeys)
        #expect(controller.state.blocksSpecialKeys)

        #expect(controller.start(durationSeconds: 30, now: start) == false)
        #expect(presenter.showCount == 1)
        #expect(blocker.startCount == 1)

        controller.tick(now: start.addingTimeInterval(59))
        #expect(controller.state.isActive)
        #expect(presenter.hideCount == 0)
        controller.tick(now: start.addingTimeInterval(60))
        #expect(controller.state.isActive == false)
        #expect(presenter.hideCount == 1)
        #expect(blocker.stopCount == 1)
        #expect(controller.isBlockingSpecialKeys == false)
        controller.tick(now: start.addingTimeInterval(61))
        #expect(presenter.hideCount == 1)
    }

    @Test func cleanScreenExitsManuallyByOverlayCallbackOrDirectCall() {
        let presenter = MockCleanScreenPresenter()
        let blocker = MockCleanScreenKeyBlocker()
        let controller = CleanScreenController(
            presenter: presenter,
            keyBlocker: blocker,
            accessibilityTrusted: { true },
            autoTicking: false
        )
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        #expect(controller.start(durationSeconds: nil, now: start))
        #expect(controller.state.isActive)
        #expect(controller.state.endsAt == nil)
        #expect(presenter.lastHint?.contains("Esc") == true)
        presenter.triggerExit()
        #expect(controller.state.isActive == false)
        #expect(presenter.hideCount == 1)
        #expect(blocker.stopCount == 1)

        #expect(controller.start(durationSeconds: nil, now: start))
        controller.exit()
        #expect(controller.state.isActive == false)
        #expect(presenter.hideCount == 2)
        #expect(blocker.stopCount == 2)
        controller.exit()
        #expect(presenter.hideCount == 2)
        #expect(blocker.stopCount == 2)
    }

    @Test func cleanScreenPermissionRefreshStartsAndStopsKeyBlocking() {
        let presenter = MockCleanScreenPresenter()
        let blocker = MockCleanScreenKeyBlocker()
        var trusted = false
        let controller = CleanScreenController(
            presenter: presenter,
            keyBlocker: blocker,
            accessibilityTrusted: { trusted },
            autoTicking: false
        )
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        #expect(controller.start(durationSeconds: 300, now: start))
        #expect(controller.state.permission == .denied)
        #expect(controller.isBlockingSpecialKeys == false)
        #expect(blocker.startCount == 0)
        #expect(presenter.showCount == 1)

        trusted = true
        controller.refreshPermission()
        #expect(controller.state.permission == .granted)
        #expect(controller.isBlockingSpecialKeys)
        #expect(blocker.startCount == 1)

        controller.refreshPermission()
        #expect(blocker.startCount == 1)

        trusted = false
        controller.refreshPermission()
        #expect(controller.state.permission == .denied)
        #expect(controller.isBlockingSpecialKeys == false)
        #expect(blocker.stopCount == 1)
        controller.exit()
    }

    @Test func cleanScreenHandlesPresenterAndBlockerFailures() {
        let presenter = MockCleanScreenPresenter()
        presenter.shouldSucceed = false
        let blocker = MockCleanScreenKeyBlocker()
        let controller = CleanScreenController(
            presenter: presenter,
            keyBlocker: blocker,
            accessibilityTrusted: { true },
            autoTicking: false
        )
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        #expect(controller.start(durationSeconds: 60, now: start) == false)
        #expect(controller.state.isActive == false)
        #expect(controller.lastError?.contains("覆盖窗口") == true)
        #expect(presenter.hideCount == 0)
        #expect(blocker.startCount == 0)

        presenter.shouldSucceed = true
        blocker.shouldSucceed = false
        #expect(controller.start(durationSeconds: 60, now: start))
        #expect(controller.state.isActive)
        #expect(controller.isBlockingSpecialKeys == false)
        #expect(controller.lastError?.contains("特殊键拦截") == true)
        #expect(presenter.hideCount == 0)
        controller.exit()
        #expect(presenter.hideCount == 1)
        #expect(blocker.stopCount == 0)
    }

    @Test func cleanScreenPreviewRendersOffscreenWithoutCreatingOverlay() {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let host = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 1000),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        host.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: CleanScreenToolView(preview: true))
        root.frame = CGRect(x: 0, y: 0, width: 900, height: 1000)
        host.contentView = root
        root.layoutSubtreeIfNeeded()
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
    }
}
