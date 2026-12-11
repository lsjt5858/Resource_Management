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

/// Concise checklist placeholder for routes without a dedicated reference
/// screenshot (`.updates`, `.startup`). Does not reuse the planet hero layout.
struct StartupUpdatesPlaceholder: View {
    let page: DesktopPage

    private struct Row: Identifiable {
        let id = UUID()
        let title: String
        let description: String
    }

    private var rows: [Row] {
        switch page {
        case .updates: [
            Row(title: "第三方应用版本检测", description: "未接入；桌面端不触发上游 CLI 自更新。"),
            Row(title: "更新日志与灰度通道", description: "未接入，不展示未核实的版本状态。")
        ]
        case .startup: [
            Row(title: "登录项读取", description: "未接入；当前不读取或修改登录项。"),
            Row(title: "启动项启用 / 禁用", description: "未接入，不申请对应权限。")
        ]
        default: []
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(page.title).font(.headline)
                PlaceholderBadge(text: "待对图")
            }
            Text("暂无独立参考图；以下为已确认的条目清单，布局等待对图后再定。")
                .font(.callout)
                .foregroundStyle(.secondary)
            ForEach(rows) { row in
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.title).font(.body.weight(.medium))
                    Text(row.description).font(.caption).foregroundStyle(.secondary)
                }
                .padding(.vertical, 10)
                if row.id != rows.last?.id { Divider().opacity(0.4) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
