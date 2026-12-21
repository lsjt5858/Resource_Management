import AppKit
import Foundation
import Testing
@testable import ResourceManagement

@MainActor private final class MockMenuBarStatusPresenter: MenuBarStatusPresenting {
    var installResult = true
    var installedTitles: [String] = []
    var updatedTitles: [String] = []
    var uninstalled = 0
    var showMenuCalls = 0
    var openPanelCalls = 0
    var openWindowCalls = 0
    func installStatusItem(title: String, target: AnyObject, action: Selector, menu: NSMenu) -> Bool {
        installedTitles.append(title)
        return installResult
    }
    func updateTitle(_ title: String) { updatedTitles.append(title) }
    func uninstallStatusItem() { uninstalled += 1 }
    func showMenu() { showMenuCalls += 1 }
    func openMainWindow() { openWindowCalls += 1 }
    func openMenuPanel() { openPanelCalls += 1 }
}

@MainActor private final class MockMenuBarStatusSampler: MenuBarStatusSampling {
    var value: Double? = 42
    func sampleCPU() -> Double? { value }
}

@MainActor @Suite struct MenuBarStatusTests {
    private func defaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "ResourceManagement.MenuBarStatus.\(UUID())"))
    }

    @Test func menuBarStatusEnableTickDisableAndPersist() throws {
        let presenter = MockMenuBarStatusPresenter()
        let sampler = MockMenuBarStatusSampler()
        let d = try defaults()
        let controller = MenuBarStatusController(presenter: presenter, sampler: sampler, defaults: d, autoTicking: false)
        #expect(!controller.isEnabled)
        #expect(controller.enable())
        #expect(controller.isEnabled)
        #expect(presenter.installedTitles == [""])
        controller.displayContent = .iconAndCPU
        controller.tick()
        #expect(controller.lastTitle == "CPU 42%")
        #expect(presenter.updatedTitles.last == "CPU 42%")
        let reloaded = MenuBarStatusController(presenter: presenter, sampler: sampler, defaults: d, autoTicking: false)
        #expect(reloaded.isEnabled)
        #expect(reloaded.displayContent == .iconAndCPU)
        reloaded.disable()
        #expect(!reloaded.isEnabled)
        #expect(presenter.uninstalled >= 1)
    }

    @Test func menuBarStatusClickRoutingRespectsSwapPreference() throws {
        let presenter = MockMenuBarStatusPresenter()
        let controller = MenuBarStatusController(
            presenter: presenter, sampler: MockMenuBarStatusSampler(), defaults: try defaults(), autoTicking: false
        )
        #expect(controller.enable())
        controller.handleClick(isRightClick: false)
        #expect(presenter.openPanelCalls == 1)
        controller.handleClick(isRightClick: true)
        #expect(presenter.showMenuCalls == 1)
        controller.swapClickActions = true
        controller.handleClick(isRightClick: false)
        #expect(presenter.showMenuCalls == 2)
        controller.handleClick(isRightClick: true)
        #expect(presenter.openPanelCalls == 2)
    }

    @Test func menuBarStatusReportsInstallFailure() throws {
        let presenter = MockMenuBarStatusPresenter()
        presenter.installResult = false
        let controller = MenuBarStatusController(
            presenter: presenter, sampler: MockMenuBarStatusSampler(), defaults: try defaults(), autoTicking: false
        )
        #expect(!controller.enable())
        #expect(!controller.isEnabled)
        #expect(controller.lastError?.contains("无法在菜单栏显示状态项") == true)
    }
}
