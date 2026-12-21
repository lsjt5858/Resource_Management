import Foundation
import Testing
@testable import ResourceManagement

@MainActor private final class MockLaunchAtLoginBackend: LaunchAtLoginBackend {
    var enabled = false
    var result = true
    var calls: [Bool] = []
    func isEnabled() -> Bool { enabled }
    func setEnabled(_ enabled: Bool) -> Bool {
        calls.append(enabled)
        if result { self.enabled = enabled }
        return result
    }
}

@MainActor private final class MockDockIconBackend: DockIconBackend {
    var result = true
    var calls: [Bool] = []
    func setHidden(_ hidden: Bool) -> Bool {
        calls.append(hidden)
        return result
    }
}

@MainActor @Suite struct AppControlPreferencesTests {
    private func defaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "ResourceManagement.AppControl.\(UUID())"))
    }

    @Test func appControlPreferencesPersistLanguageAIEntryAndFastUninstall() throws {
        let d = try defaults()
        let launch = MockLaunchAtLoginBackend()
        let dock = MockDockIconBackend()
        let controller = AppControlPreferencesController(defaults: d, launchBackend: launch, dockBackend: dock)
        #expect(controller.language == .system)
        #expect(controller.showsAIEntry)
        #expect(!controller.fastUninstall)
        controller.language = .en
        controller.showsAIEntry = false
        controller.fastUninstall = true
        let reloaded = AppControlPreferencesController(defaults: d, launchBackend: launch, dockBackend: dock)
        #expect(reloaded.language == .en)
        #expect(!reloaded.showsAIEntry)
        #expect(reloaded.fastUninstall)
    }

    @Test func appControlPreferencesLaunchAtLoginAndDockIconUseBackends() throws {
        let d = try defaults()
        let launch = MockLaunchAtLoginBackend()
        let dock = MockDockIconBackend()
        let controller = AppControlPreferencesController(defaults: d, launchBackend: launch, dockBackend: dock)
        #expect(controller.setLaunchAtLogin(true))
        #expect(controller.launchAtLogin)
        #expect(launch.calls == [true])
        launch.result = false
        #expect(!controller.setLaunchAtLogin(false))
        #expect(controller.lastError?.contains("登录时自动启动") == true)
        #expect(controller.setHideDockIcon(true))
        #expect(controller.hideDockIcon)
        #expect(dock.calls == [true])
        let reloaded = AppControlPreferencesController(defaults: d, launchBackend: launch, dockBackend: dock)
        #expect(reloaded.hideDockIcon)
        reloaded.restoreDockOnLaunch()
        #expect(dock.calls == [true, true])
        #expect(InterfaceCopy.text("清理", locale: InterfaceLanguagePreference.en.locale) == "Clean")
        dock.result = false
        #expect(!reloaded.setHideDockIcon(false))
        #expect(reloaded.lastError?.contains("程序坞") == true)
    }
}
