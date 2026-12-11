import ResourceCore
import SwiftUI

/// Neutral hero placeholder for owned routes whose backend action has not
/// shipped. Navigation reaches the surface; every primary action is disabled
/// and no host data is read. Routes without a dedicated reference image are
/// marked 待对图; routes with a reference image but no action are marked 待开发.
struct PlaceholderDashboardPage: View {
    let page: DesktopPage
    let preview: Bool

    private var statusBadge: String {
        page.referenceImage == nil ? "待对图" : "待开发"
    }

    var body: some View {
        VStack(spacing: 18) {
            DashboardCenterpiece(accent: DashboardTheme.accent(page.primary))
            Text(page.title).font(.largeTitle.weight(.semibold))
            Text(note).font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button(action: {}) { Text(buttonTitle) }
                    .disabled(true)
                    .buttonStyle(.bordered)
                PlaceholderBadge(text: statusBadge)
                if preview { SampleBadge() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private var buttonTitle: String {
        switch page {
        case .optimize: "优化 Mac"
        case .ai: "扫描 AI 数据"
        default: page.title
        }
    }

    private var note: String {
        switch page {
        case .optimize: "优化动作尚未接入：不执行内存清理、风扇调节或任何系统设置更改。"
        case .ai: "待补缓存、会话及工作树的归属判定；当前不会扫描或修改这些数据。"
        default: "该入口尚未接入后端动作；导航可到达，不执行系统更改。"
        }
    }
}
