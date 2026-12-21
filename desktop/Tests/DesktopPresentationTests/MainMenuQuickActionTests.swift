import Foundation
import Testing
@testable import ResourceManagement

@MainActor @Suite struct MainMenuQuickActionTests {
    private func makeDependencies(
        calls: @escaping (MainMenuQuickAction) -> Void,
        outcome: @escaping (MainMenuQuickAction) -> MainMenuQuickActionResult = { .completed($0.rawValue) }
    ) -> MainMenuQuickActionDependencies {
        MainMenuQuickActionDependencies(
            toggleKeepAwake: { calls(.keepAwake); return outcome(.keepAwake) },
            startCleanScreen: { calls(.cleanScreen); return outcome(.cleanScreen) },
            toggleExternalDisplay: { calls(.externalDisplay); return outcome(.externalDisplay) },
            startFanCooling: { calls(.fanCooling); return outcome(.fanCooling) },
            toggleDesktopVisibility: { calls(.hideDesktop); return outcome(.hideDesktop) }
        )
    }

    @Test func mainMenuQuickActionsDispatchEachActionAndRecordOutcome() {
        var calls: [MainMenuQuickAction] = []
        let controller = MainMenuQuickActionController(dependencies: makeDependencies { calls.append($0) })
        for action in MainMenuQuickAction.allCases {
            let outcome = controller.perform(action)
            #expect(outcome == .completed(action.rawValue))
            #expect(controller.lastOutcome == outcome)
        }
        #expect(calls == MainMenuQuickAction.allCases)
    }

    @Test func mainMenuQuickActionsPreserveBlockedAndFailedOutcomes() {
        let blocked = MainMenuQuickActionController(dependencies: makeDependencies(calls: { _ in }, outcome: { _ in .blocked("未发现外接显示器。") }))
        let blockedOutcome = blocked.perform(.externalDisplay)
        #expect(blockedOutcome == .blocked("未发现外接显示器。"))
        #expect(blockedOutcome.title.contains("已阻止"))

        let failed = MainMenuQuickActionController(dependencies: makeDependencies(calls: { _ in }, outcome: { _ in .failed("无法隐藏桌面。") }))
        let failedOutcome = failed.perform(.hideDesktop)
        #expect(failedOutcome == .failed("无法隐藏桌面。"))
        #expect(failedOutcome.title.contains("失败"))
    }

    @Test func mainMenuEntriesExposeAllQuickActionsAndUpdateRoute() {
        let entries = MainMenuDropdown.entries
        #expect(entries.first { $0.id == "keepAwake" }?.quickAction == .keepAwake)
        #expect(entries.first { $0.id == "cleanScreen" }?.quickAction == .cleanScreen)
        #expect(entries.first { $0.id == "externalDisplay" }?.quickAction == .externalDisplay)
        #expect(entries.first { $0.id == "fanCooling" }?.quickAction == .fanCooling)
        #expect(entries.first { $0.id == "hideDesktop" }?.quickAction == .hideDesktop)
        #expect(entries.first { $0.id == "appUpdate" }?.route == .updates)
        #expect(entries.allSatisfy { $0.route != nil || $0.quickAction != nil })
    }
}
