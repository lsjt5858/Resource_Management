import ResourceCore
import SwiftUI

/// Checklist placeholder for `.tools`, `.diagnostics` and `.about`. These
/// routes have no reference screenshot, so the view lists only confirmed
/// expected items marked 待对图; it does not guess login, diagnostics or
/// settings layout from other products.
struct PlaceholderChecklistView: View {
    let page: DesktopPage

    private let panelWidth: CGFloat = 560

    var body: some View {
        ScrollView {
            VStack {
                VStack(alignment: .leading, spacing: 16) {
                    Text(page.title).font(.largeTitle.weight(.semibold))
                    Text(footnote)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    ForEach(rows, id: \.title) { row in
                        HStack(alignment: .top, spacing: 16) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.title).font(.body.weight(.medium))
                                Text(row.description).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 16)
                            PlaceholderBadge(text: row.badge)
                        }
                        .padding(.vertical, 10)
                        if row.title != rows.last?.title { Divider().opacity(0.4) }
                    }
                }
                .padding(24)
                .frame(maxWidth: panelWidth)
                .background(RoundedRectangle(cornerRadius: 16).fill(.quaternary))
            }
            .frame(maxWidth: .infinity)
            .padding(24)
        }
    }

    private var footnote: String {
        switch page {
        case .tools: "暂无系统工具页参考图。以下为已确认的能力清单，条目均未接入，布局等待对图后再定。"
        case .diagnostics: "暂无诊断页参考图。以下为已确认的诊断条目清单，不猜测登录、权限授予或报告界面。"
        case .about: "暂无关于页参考图。以下为已确认的信息条目清单；不使用官方 Logo，不展示未核实的版本或许可证状态。"
        default: "暂无参考图，条目等待对图。"
        }
    }

    private var rows: [ChecklistRow] {
        switch page {
        case .tools: [
            ChecklistRow(title: "维护任务与结果报告", description: "逐项说明可执行的维护动作与读取结果，暂不运行。"),
            ChecklistRow(title: "风扇与充电助手", description: "风扇转速、充电上限等硬件调节，安装需管理员确认，本版不申请。"),
            ChecklistRow(title: "保持常亮与清洁屏幕", description: "合盖任务、屏幕锁定与快捷键，未接入。"),
            ChecklistRow(title: "桌面与显示器工具", description: "隐藏桌面、外屏开关与外屏亮度音量，未接入。")
        ]
        case .diagnostics: [
            ChecklistRow(title: "健康分扣分因素", description: "在现有健康分之外列出可解释的扣分来源，字段待补。"),
            ChecklistRow(title: "专项诊断", description: "定向检查常见故障与可修复项，未接入，不执行修复。"),
            ChecklistRow(title: "诊断报告导出", description: "汇总只读诊断结果供排查，导出动作未接入。")
        ]
        case .about: [
            ChecklistRow(title: "版本与构建信息", description: "展示本应用版本、构建与来源仓库，取值未核实前不展示。"),
            ChecklistRow(title: "开源许可证", description: "列出 CLI 与依赖的许可证文本，未整理。"),
            ChecklistRow(title: "第三方致谢", description: "参考图中出现的第三方动画致谢条目，待对图后补全。"),
            ChecklistRow(title: "许可证与设备管理", description: "自用版不接入购买、试用或许可证设备管理。", badge: "不适用")
        ]
        default: []
        }
    }
}

private struct ChecklistRow {
    let title: String
    let description: String
    let badge: String

    init(title: String, description: String, badge: String = "待对图") {
        self.title = title
        self.description = description
        self.badge = badge
    }
}
