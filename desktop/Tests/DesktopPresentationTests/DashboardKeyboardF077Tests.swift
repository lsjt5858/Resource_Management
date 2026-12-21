import ResourceCore
import Testing
@testable import ResourceManagement

@Test func f077PrimaryShortcutsKeepTheSameOrderAsTheDashboardTabs() {
    #expect(DashboardKeyboardF077.destinations.map(\.digit) == ["1", "2", "3", "4", "5"])
    #expect(DashboardKeyboardF077.destinations.map(\.page) == DesktopPage.primaryTabs)
}

@Test func arrowNavigationStopsAtTheEndsAndUsesTheParentOfSoftwarePages() {
    #expect(DashboardKeyboardF077.adjacent(to: .clean, offset: -1) == nil)
    #expect(DashboardKeyboardF077.adjacent(to: .status, offset: 1) == nil)
    #expect(DashboardKeyboardF077.adjacent(to: .updates, offset: 1) == .optimize)
    #expect(DashboardKeyboardF077.adjacent(to: .disk, offset: -1) == .optimize)
}

@Test func auxiliaryPanelsReturnToTheExactSoftwareTabAndDoNotStackSiblingTabs() {
    var navigation = DashboardNavigation(.startup)
    navigation.open(.preferencesGeneral)
    navigation.open(.preferencesMenu)
    navigation.open(.menuPanel)
    #expect(navigation.primaryRoute == .startup)
    #expect(navigation.panel == .menuPanel)
    navigation.closePanel()
    #expect(navigation.panel == .preferencesMenu)
    navigation.closePanel()
    #expect(navigation.panel == nil && navigation.primaryRoute == .startup)
    navigation.open(.network)
    navigation.open(.speed)
    navigation.open(.status)
    #expect(navigation.panel == nil && navigation.primaryRoute == .status)
}

@MainActor @Test func menuKeyboardWrapsBetweenAvailableItems() {
    #expect(MainMenuDropdown.step(from: nil, by: 1) == "keepAwake")
    #expect(MainMenuDropdown.step(from: "settings", by: 1) == "appUpdate")
    #expect(MainMenuDropdown.step(from: "appUpdate", by: 1) == "about")
    #expect(MainMenuDropdown.step(from: "about", by: 1) == "keepAwake")
    #expect(MainMenuDropdown.step(from: "keepAwake", by: -1) == "about")
}

@Test func f077RefreshShortcutNeverStartsAnUnsupportedReadOrInterruptsAnActiveOne() {
    func canRefresh(_ page: DesktopPage, preview: Bool = false, busy: Bool = false,
                    disk: Bool = false, project: Bool = false) -> Bool {
        DashboardKeyboardF077.canRefresh(page, preview: preview, busy: busy, hasDisk: disk, hasProject: project)
    }
    #expect(canRefresh(.status))
    #expect(canRefresh(.apps))
    #expect(!canRefresh(.status, preview: true))
    #expect(!canRefresh(.apps, busy: true))
    #expect(!canRefresh(.disk))
    #expect(canRefresh(.disk, disk: true))
    #expect(!canRefresh(.clean))
    #expect(canRefresh(.clean, project: true))
    #expect(!canRefresh(.tools, disk: true, project: true))
    #expect(!canRefresh(.updates))
}
