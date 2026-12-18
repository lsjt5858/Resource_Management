import AppKit
import SwiftUI
import Testing
@testable import ResourceManagement

@MainActor
private final class MockMenuBarRunnerPresenter: MenuBarRunnerPresenting {
    var reduceMotionEnabled = false
    var cpuLoad = 0.0
    var idleSeconds: TimeInterval = 0
    var installResult = true
    var installCount = 0
    var uninstallCount = 0
    var openMainWindowCount = 0
    var installedImage: NSImage?
    var installedMenu: NSMenu?
    var imageUpdates: [NSImage] = []

    func installStatusItem(image: NSImage, menu: NSMenu) -> Bool {
        installCount += 1
        guard installResult else { return false }
        installedImage = image
        installedMenu = menu
        return true
    }

    func updateImage(_ image: NSImage) {
        imageUpdates.append(image)
        installedImage = image
    }

    func uninstallStatusItem() {
        uninstallCount += 1
        installedImage = nil
        installedMenu = nil
    }

    func openMainWindow() {
        openMainWindowCount += 1
    }
}

@MainActor
@Suite struct MenuBarRunnerTests {
    private func makeDefaults() -> (suite: String, defaults: UserDefaults) {
        let suite = "ResourceManagement.F058.Controller.\(UUID())"
        return (suite, UserDefaults(suiteName: suite)!)
    }

    @Test func menuBarRunnerInstallsMenuPersistsAndUninstalls() {
        let (suite, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let presenter = MockMenuBarRunnerPresenter()
        let controller = MenuBarRunnerController(
            presenter: presenter, defaults: defaults, startTimerOnEnable: false
        )
        #expect(!controller.isEnabled)
        #expect(presenter.installCount == 0)

        #expect(controller.enable())
        #expect(controller.isEnabled)
        #expect(presenter.installCount == 1)
        #expect(presenter.installedImage != nil)
        let titles = presenter.installedMenu?.items.map(\.title) ?? []
        #expect(titles == ["打开主窗口", "切换保持常亮", "清洁屏幕…", "", "退出资源管理"])
        #expect(defaults.bool(forKey: "menuBarRunner.enabled"))

        controller.style = .walker
        controller.direction = .left
        controller.animationMode = .static
        #expect(!presenter.imageUpdates.isEmpty)
        #expect(defaults.string(forKey: "menuBarRunner.style") == "walker")
        #expect(defaults.string(forKey: "menuBarRunner.direction") == "left")
        #expect(defaults.string(forKey: "menuBarRunner.animation") == "static")

        controller.disable()
        #expect(!controller.isEnabled)
        #expect(presenter.uninstallCount == 1)
        #expect(defaults.bool(forKey: "menuBarRunner.enabled") == false)

        presenter.installResult = false
        #expect(controller.enable() == false)
        #expect(!controller.isEnabled)
        #expect(controller.lastError?.contains("菜单栏") == true)
        #expect(defaults.bool(forKey: "menuBarRunner.enabled") == false)
    }

    @Test func menuBarRunnerAnimationSpeedAndStaticRulesFollowLoadMotionAndIdle() {
        let (suite, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let presenter = MockMenuBarRunnerPresenter()
        let controller = MenuBarRunnerController(
            presenter: presenter, defaults: defaults, startTimerOnEnable: false
        )
        #expect(controller.enable())
        presenter.cpuLoad = 0
        #expect(abs(controller.currentAnimationInterval - 0.55) < 0.001)
        presenter.cpuLoad = 1
        #expect(abs(controller.currentAnimationInterval - 0.13) < 0.001)

        presenter.cpuLoad = 0
        controller.tick(now: 0)
        controller.tick(now: 0.4)
        #expect(presenter.imageUpdates.isEmpty)
        controller.tick(now: 0.56)
        #expect(presenter.imageUpdates.count == 1)

        presenter.cpuLoad = 1
        controller.tick(now: 0.70)
        #expect(presenter.imageUpdates.count == 2)

        presenter.reduceMotionEnabled = true
        #expect(controller.isEffectivelyStatic)
        controller.tick(now: 2.0)
        #expect(presenter.imageUpdates.count == 2)
        controller.tick(now: 4.0)
        #expect(presenter.imageUpdates.count == 2)

        presenter.reduceMotionEnabled = false
        presenter.idleSeconds = 200
        #expect(controller.isEffectivelyStatic)
        controller.tick(now: 5.0)
        #expect(presenter.imageUpdates.count == 2)

        presenter.idleSeconds = 0
        controller.animationMode = .static
        #expect(controller.isEffectivelyStatic)
        controller.tick(now: 6.0)
        controller.tick(now: 8.0)
        controller.animationMode = .dynamic
        #expect(!controller.isEffectivelyStatic)

        // 持久化后重建控制器保持形象设置。
        controller.style = .hare
        controller.direction = .left
        let reloadedPresenter = MockMenuBarRunnerPresenter()
        let reloaded = MenuBarRunnerController(
            presenter: reloadedPresenter, defaults: defaults, startTimerOnEnable: false
        )
        #expect(reloaded.style == .hare)
        #expect(reloaded.direction == .left)
        #expect(reloaded.isEnabled)
        reloaded.disable()
    }

    @Test func menuBarRunnerSettingsPreviewRendersOffscreenWithoutStatusItem() {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let host = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 1000),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        host.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: MenuBarRunnerSettingsView(preview: true))
        root.frame = CGRect(x: 0, y: 0, width: 900, height: 1000)
        host.contentView = root
        root.layoutSubtreeIfNeeded()
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
    }
}
