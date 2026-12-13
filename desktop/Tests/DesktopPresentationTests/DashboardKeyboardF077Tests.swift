import ResourceCore
import Testing
@testable import ResourceManagement

@Test func f077PrimaryShortcutsKeepTheSameOrderAsTheDashboardTabs() {
    #expect(DashboardKeyboardF077.destinations.map(\.digit) == ["1", "2", "3", "4", "5"])
    #expect(DashboardKeyboardF077.destinations.map(\.page) == DesktopPage.primaryTabs)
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
