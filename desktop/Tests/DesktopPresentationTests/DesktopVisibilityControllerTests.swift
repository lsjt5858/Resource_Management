import AppKit
import SwiftUI
import Testing
@testable import ResourceManagement

@MainActor
private final class MockDesktopVisibilityBackend: DesktopVisibilityBackend {
    var createDesktop: Bool? = true
    var hideWidgets: Bool? = false
    var attempts: [(domain: String, key: String, value: Bool)] = []
    var failWriteKey: String?
    var restartResult = true
    var restartCount = 0

    func readBool(domain: String, key: String) -> Bool? {
        if domain == DesktopVisibilityController.finderDomain,
           key == DesktopVisibilityController.finderKey {
            return createDesktop
        }
        if domain == DesktopVisibilityController.windowManagerDomain,
           key == DesktopVisibilityController.widgetsKey {
            return hideWidgets
        }
        return nil
    }

    func writeBool(domain: String, key: String, value: Bool) -> Bool {
        attempts.append((domain, key, value))
        if key == failWriteKey { return false }
        if domain == DesktopVisibilityController.finderDomain,
           key == DesktopVisibilityController.finderKey {
            createDesktop = value
        } else if domain == DesktopVisibilityController.windowManagerDomain,
                  key == DesktopVisibilityController.widgetsKey {
            hideWidgets = value
        }
        return true
    }

    func restartFinder() -> Bool {
        restartCount += 1
        return restartResult
    }
}

@MainActor
@Suite struct DesktopVisibilityControllerTests {
    private func makeDefaults() -> (suite: String, defaults: UserDefaults) {
        let suite = "ResourceManagement.F062.Controller.\(UUID())"
        return (suite, UserDefaults(suiteName: suite)!)
    }

    @Test func desktopVisibilityHidesAndRestoresOriginalWidgetSetting() {
        let (suite, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let backend = MockDesktopVisibilityBackend()
        backend.createDesktop = true
        backend.hideWidgets = false
        let controller = DesktopVisibilityController(backend: backend, defaults: defaults)
        #expect(controller.isHidden == false)

        #expect(controller.hide())
        #expect(controller.isHidden)
        #expect(backend.restartCount == 1)
        #expect(backend.attempts.suffix(2).map(\.key) == [
            DesktopVisibilityController.finderKey,
            DesktopVisibilityController.widgetsKey
        ])
        #expect(backend.createDesktop == false)
        #expect(backend.hideWidgets == true)
        #expect(defaults.bool(forKey: "desktopVisibility.backup.present"))
        #expect(controller.hide() == false)
        #expect(backend.restartCount == 1)

        #expect(controller.restore())
        #expect(controller.isHidden == false)
        #expect(backend.restartCount == 2)
        #expect(backend.createDesktop == true)
        #expect(backend.hideWidgets == false)
        #expect(defaults.bool(forKey: "desktopVisibility.backup.present") == false)
        #expect(controller.restore() == false)
        #expect(backend.restartCount == 2)

        // 原有小组件为隐藏时，恢复后仍保持隐藏。
        let secondSuite = "ResourceManagement.F062.Controller2.\(UUID())"
        let secondDefaults = UserDefaults(suiteName: secondSuite)!
        defer { secondDefaults.removePersistentDomain(forName: secondSuite) }
        let secondBackend = MockDesktopVisibilityBackend()
        secondBackend.createDesktop = true
        secondBackend.hideWidgets = true
        let second = DesktopVisibilityController(backend: secondBackend, defaults: secondDefaults)
        #expect(second.hide())
        #expect(secondBackend.hideWidgets == true)
        #expect(second.restore())
        #expect(secondBackend.createDesktop == true)
        #expect(secondBackend.hideWidgets == true)
    }

    @Test func desktopVisibilityRestoresAcrossControllerRestartUsingSavedBackup() {
        let (suite, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let backend = MockDesktopVisibilityBackend()
        backend.createDesktop = true
        backend.hideWidgets = false
        let first = DesktopVisibilityController(backend: backend, defaults: defaults)
        #expect(first.hide())
        #expect(backend.restartCount == 1)

        let restarted = DesktopVisibilityController(backend: backend, defaults: defaults)
        #expect(restarted.isHidden)
        #expect(restarted.restore())
        #expect(restarted.isHidden == false)
        #expect(backend.createDesktop == true)
        #expect(backend.hideWidgets == false)
        #expect(backend.restartCount == 2)
    }

    @Test func desktopVisibilityRollsBackWhenFinderRestartOrWriteFails() {
        let (suite, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let backend = MockDesktopVisibilityBackend()
        backend.createDesktop = true
        backend.hideWidgets = false
        backend.restartResult = false
        let controller = DesktopVisibilityController(backend: backend, defaults: defaults)

        #expect(controller.hide() == false)
        #expect(controller.isHidden == false)
        #expect(backend.createDesktop == true)
        #expect(backend.hideWidgets == false)
        #expect(backend.restartCount == 2)
        #expect(controller.lastError?.contains("重启访达") == true)
        #expect(defaults.bool(forKey: "desktopVisibility.backup.present") == false)

        backend.restartResult = true
        backend.attempts.removeAll()
        backend.restartCount = 0
        backend.failWriteKey = DesktopVisibilityController.widgetsKey
        #expect(controller.hide() == false)
        #expect(controller.isHidden == false)
        #expect(backend.createDesktop == true)
        #expect(backend.hideWidgets == false)
        #expect(backend.restartCount == 0)
        #expect(controller.lastError?.contains("写入") == true)
        #expect(defaults.bool(forKey: "desktopVisibility.backup.present") == false)
    }

    @Test func desktopVisibilityPreviewRendersOffscreenWithoutCommandExecution() {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let host = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 1000),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        host.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: DesktopVisibilityToolView(preview: true))
        root.frame = CGRect(x: 0, y: 0, width: 900, height: 1000)
        host.contentView = root
        root.layoutSubtreeIfNeeded()
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
    }
}
