import ResourceCore
import SwiftUI

/// 主菜单右上角的状态提示（例如“已开启”“降温中”“需助手”）。
enum MainMenuStatusBadge: Equatable {
    case active(String)
    case muted(String)

    var text: String {
        switch self {
        case .active(let text), .muted(let text): return text
        }
    }
}

struct MainMenuStatusInputs: Equatable {
    var keepAwakeActive = false
    var cleanScreenActive = false
    var externalDisplayCount = 0
    var externalDisplayOff = false
    var fanTier: FanBurst.Tier? = nil
    var desktopHidden = false
}

enum MainMenuStatusResolver {
    static func badge(for action: MainMenuQuickAction, inputs: MainMenuStatusInputs) -> MainMenuStatusBadge? {
        switch action {
        case .keepAwake:
            return inputs.keepAwakeActive ? .active("已开启") : nil
        case .cleanScreen:
            return inputs.cleanScreenActive ? .active("清洁中") : nil
        case .externalDisplay:
            if inputs.externalDisplayCount == 0 { return .muted("未检测到") }
            return inputs.externalDisplayOff ? .active("已关闭") : nil
        case .fanCooling:
            guard let tier = inputs.fanTier else { return nil }
            return .active(tier == .cooling ? "降温中" : "强冷中")
        case .hideDesktop:
            return inputs.desktopHidden ? .active("已隐藏") : nil
        }
    }
}

/// 主菜单快捷动作的结果提示。阻止/失败仍保留明确原因；硬件助手缺失时提供
/// 打开系统工具的后续入口，避免点击后无处可去。
struct MenuActionFeedback: Identifiable, Equatable {
    enum Style: Equatable { case success, warning, failure }

    let id: UUID
    let text: String
    let style: Style
    let routeTitle: String?
    let route: DesktopPage?

    init(action: MainMenuQuickAction, outcome: MainMenuQuickActionResult) {
        id = UUID()
        switch outcome {
        case .completed(let detail):
            text = detail
            style = .success
            routeTitle = nil
            route = nil
        case .blocked(let reason):
            text = reason
            style = .warning
            routeTitle = nil
            route = nil
        case .failed(let reason):
            text = reason
            style = .failure
            routeTitle = nil
            route = nil
        }
    }

    var icon: String {
        switch style {
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .failure: return "xmark.octagon.fill"
        }
    }

    var tint: Color {
        switch style {
        case .success: return DashboardTheme.mint
        case .warning: return DashboardTheme.amber
        case .failure: return Color.orange
        }
    }
}

struct MenuActionToast: View {
    let feedback: MenuActionFeedback
    let onRoute: (DesktopPage) -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: feedback.icon)
                .foregroundStyle(feedback.tint)
                .accessibilityHidden(true)
            Text(feedback.text)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if let title = feedback.routeTitle, let route = feedback.route {
                Button(title) { onRoute(route) }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DashboardTheme.mint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(DashboardTheme.mint.opacity(0.14), in: Capsule())
                    .accessibilityIdentifier("menu.feedback.action")
            }
            Button(action: onDismiss) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("关闭提示")
            .accessibilityIdentifier("menu.feedback.dismiss")
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .background {
            RoundedRectangle(cornerRadius: 12).fill(.regularMaterial)
                .overlay { RoundedRectangle(cornerRadius: 12).fill(DashboardTheme.surface) }
        }
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(feedback.tint.opacity(0.34)) }
        .shadow(color: .black.opacity(0.32), radius: 16, y: 7)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("menu.feedback")
    }
}
