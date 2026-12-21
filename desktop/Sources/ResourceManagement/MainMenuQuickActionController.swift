import Combine
import Foundation

/// F179 · 主菜单快捷入口真实动作。
///
/// 主菜单不再把已实现的系统工具显示为禁用项：保持常亮、清洁屏幕、关闭外屏、
/// 风扇降温、隐藏桌面直接调用对应控制器，失败或阻止时返回明确原因；检查更新
/// 走软件更新页。
enum MainMenuQuickAction: String, CaseIterable, Equatable, Sendable {
    case keepAwake
    case cleanScreen
    case externalDisplay
    case fanCooling
    case hideDesktop
}

enum MainMenuQuickActionResult: Equatable, Sendable {
    case completed(String)
    case blocked(String)
    case failed(String)

    var title: String {
        switch self {
        case .completed(let detail): return detail
        case .blocked(let reason): return "已阻止：\(reason)"
        case .failed(let reason): return "失败：\(reason)"
        }
    }
}

@MainActor
struct MainMenuQuickActionDependencies {
    let toggleKeepAwake: () -> MainMenuQuickActionResult
    let startCleanScreen: () -> MainMenuQuickActionResult
    let toggleExternalDisplay: () -> MainMenuQuickActionResult
    let startFanCooling: () -> MainMenuQuickActionResult
    let toggleDesktopVisibility: () -> MainMenuQuickActionResult

    func perform(_ action: MainMenuQuickAction) -> MainMenuQuickActionResult {
        switch action {
        case .keepAwake: return toggleKeepAwake()
        case .cleanScreen: return startCleanScreen()
        case .externalDisplay: return toggleExternalDisplay()
        case .fanCooling: return startFanCooling()
        case .hideDesktop: return toggleDesktopVisibility()
        }
    }

    static let live = MainMenuQuickActionDependencies(
        toggleKeepAwake: {
            let controller = KeepAwakeController.shared
            if controller.state.isActive {
                controller.stop()
                return .completed("已关闭保持常亮。")
            }
            guard controller.start(target: .both, duration: .continuous) else {
                return .failed(controller.lastError ?? "无法启动保持常亮。")
            }
            return .completed("已开启保持常亮（屏幕与任务）。")
        },
        startCleanScreen: {
            let controller = CleanScreenController.shared
            if controller.state.isActive {
                controller.exit()
                return .completed("已退出清洁屏幕。")
            }
            guard controller.start(durationSeconds: nil) else {
                return .failed(controller.lastError ?? "无法开始清洁屏幕。")
            }
            return .completed("已进入清洁屏幕，按 Esc 或退出按钮结束。")
        },
        toggleExternalDisplay: {
            let controller = DisplayPowerController.shared
            controller.refresh()
            let external = controller.displays.filter { !$0.isBuiltin }
            guard !external.isEmpty else { return .blocked("未发现外接显示器。") }
            let anyOff = external.contains { controller.states[$0.id] == false }
            if anyOff {
                for display in external where controller.states[display.id] == false {
                    _ = controller.setPower(displayID: display.id, on: true)
                }
                return .completed("已重新开启外接显示器。")
            }
            var closed = 0
            var lastReason: String?
            for display in external where controller.states[display.id] != false {
                let outcome = controller.setPower(displayID: display.id, on: false)
                switch outcome {
                case .completed: closed += 1
                case .blocked(let reason), .failed(let reason): lastReason = reason
                }
            }
            if closed > 0 {
                return .completed("已关闭 \(closed) 个外接显示器（保持供电与连接）。")
            }
            return .blocked(lastReason ?? "无法关闭外接显示器。")
        },
        startFanCooling: {
            let controller = FanControlController.shared
            controller.refresh()
            switch controller.setMode(.cooling) {
            case .applied(let mode):
                return .completed("已切换风扇档位：\(mode.title)。")
            case .unchanged:
                return .completed("风扇已处于降温档。")
            case .rejected(let availability):
                return .blocked(availability.message)
            }
        },
        toggleDesktopVisibility: {
            let controller = DesktopVisibilityController.shared
            controller.refreshState()
            if controller.isHidden {
                guard controller.restore() else {
                    return .failed(controller.lastError ?? "无法恢复桌面显示。")
                }
                return .completed("已恢复桌面图标和小组件。")
            }
            guard controller.hide() else {
                return .failed(controller.lastError ?? "无法隐藏桌面。")
            }
            return .completed("已隐藏桌面图标和小组件。")
        }
    )
}

@MainActor
final class MainMenuQuickActionController: ObservableObject {
    @Published private(set) var lastOutcome: MainMenuQuickActionResult?

    private let dependencies: MainMenuQuickActionDependencies

    init(dependencies: MainMenuQuickActionDependencies = .live) {
        self.dependencies = dependencies
    }

    @discardableResult
    func perform(_ action: MainMenuQuickAction) -> MainMenuQuickActionResult {
        let outcome = dependencies.perform(action)
        lastOutcome = outcome
        return outcome
    }
}
