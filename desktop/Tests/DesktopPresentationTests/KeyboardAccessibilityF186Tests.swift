import Testing
@testable import ResourceCore
@testable import ResourceManagement

@Suite struct KeyboardAccessibilityF186Tests {
    @Test func keyboardAdjacentNavigatesPrimarySettingsSoftwareAndNetworkGroups() {
        #expect(DashboardKeyboardF077.adjacent(to: .clean, offset: 1) == .apps)
        #expect(DashboardKeyboardF077.adjacent(to: .preferencesGeneral, offset: 1, within: DesktopPage.settingsTabs) == .preferencesTools)
        #expect(DashboardKeyboardF077.adjacent(to: .preferencesMenu, offset: 1, within: DesktopPage.settingsTabs) == nil)
        #expect(DashboardKeyboardF077.adjacent(to: .apps, offset: 1, within: DesktopPage.softwareTabs) == .updates)
        #expect(DashboardKeyboardF077.adjacent(to: .network, offset: 1, within: DesktopPage.networkTabs) == .speed)
        #expect(DashboardKeyboardF077.adjacent(to: .speed, offset: 1, within: DesktopPage.networkTabs) == nil)
    }

    @Test func keyboardDestinationsAndAccessibilityMetadataCoverAllPrimaryAndAuxiliaryPages() {
        #expect(DashboardKeyboardF077.settingsDestinations == DesktopPage.settingsTabs)
        #expect(DashboardKeyboardF077.softwareDestinations == DesktopPage.softwareTabs)
        #expect(DashboardKeyboardF077.networkDestinations == DesktopPage.networkTabs)
        #expect(DashboardKeyboardF077.accessibilityLabel(for: .status) == "状态")
        #expect(DashboardKeyboardF077.accessibilityHint(for: .clean).contains("⌘1"))
        #expect(DashboardKeyboardF077.accessibilityHint(for: .tools) == "打开系统工具")
        #expect(DashboardKeyboardF077.accessibilityHint(for: .preferencesTools).contains("设置"))
    }
}
