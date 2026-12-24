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

    @Test func mainMenuStatusResolverReflectsActiveStatesAndUnavailableHardware() {
        let idle = MainMenuStatusInputs()
        #expect(MainMenuStatusResolver.badge(for: .keepAwake, inputs: idle) == nil)
        #expect(MainMenuStatusResolver.badge(for: .cleanScreen, inputs: idle) == nil)
        #expect(MainMenuStatusResolver.badge(for: .externalDisplay, inputs: idle) == .muted("未检测到"))
        #expect(MainMenuStatusResolver.badge(for: .fanCooling, inputs: idle) == nil)
        #expect(MainMenuStatusResolver.badge(for: .hideDesktop, inputs: idle) == nil)

        var active = MainMenuStatusInputs()
        active.keepAwakeActive = true
        active.cleanScreenActive = true
        active.externalDisplayCount = 1
        active.externalDisplayOff = true
        active.fanTier = .cooling
        active.desktopHidden = true
        #expect(MainMenuStatusResolver.badge(for: .keepAwake, inputs: active) == .active("已开启"))
        #expect(MainMenuStatusResolver.badge(for: .cleanScreen, inputs: active) == .active("清洁中"))
        #expect(MainMenuStatusResolver.badge(for: .externalDisplay, inputs: active) == .active("已关闭"))
        #expect(MainMenuStatusResolver.badge(for: .fanCooling, inputs: active) == .active("降温中"))
        #expect(MainMenuStatusResolver.badge(for: .hideDesktop, inputs: active) == .active("已隐藏"))

        active.fanTier = .strong
        #expect(MainMenuStatusResolver.badge(for: .fanCooling, inputs: active) == .active("强冷中"))
        active.fanTier = nil
        #expect(MainMenuStatusResolver.badge(for: .fanCooling, inputs: active) == nil)

        active.externalDisplayOff = false
        #expect(MainMenuStatusResolver.badge(for: .externalDisplay, inputs: active) == nil)
    }

    @Test func menuActionFeedbackExplainsOutcomesWithoutHardwareHelperRoute() {
        let success = MenuActionFeedback(action: .keepAwake, outcome: .completed("已开启保持常亮（屏幕与任务）。"))
        #expect(success.style == .success)
        #expect(success.text.contains("保持常亮"))
        #expect(success.route == nil && success.routeTitle == nil)

        let fanBlocked = MenuActionFeedback(action: .fanCooling, outcome: .blocked("未读取到风扇档位。"))
        #expect(fanBlocked.style == .warning)
        #expect(fanBlocked.route == nil && fanBlocked.routeTitle == nil)

        let fanFailed = MenuActionFeedback(action: .fanCooling, outcome: .failed("无法控制风扇。"))
        #expect(fanFailed.style == .failure)
        #expect(fanFailed.route == nil)

        let displayBlocked = MenuActionFeedback(action: .externalDisplay, outcome: .blocked("未发现外接显示器。"))
        #expect(displayBlocked.route == nil)
        let desktopFailed = MenuActionFeedback(action: .hideDesktop, outcome: .failed("无法隐藏桌面。"))
        #expect(desktopFailed.route == nil && desktopFailed.style == .failure)
    }
}
