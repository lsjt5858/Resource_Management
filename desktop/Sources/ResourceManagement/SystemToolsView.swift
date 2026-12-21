import SwiftUI

struct SystemToolsView: View {
    let preview: Bool

    private let panelWidth: CGFloat = 560

    var body: some View {
        ScrollView {
            VStack {
                VStack(alignment: .leading, spacing: 16) {
                    Text("系统工具").font(.largeTitle.weight(.semibold))
                    MountedVolumesF061View(preview: preview)
                    Divider()
                    KeepAwakeToolView(preview: preview)
                    Divider()
                    CleanScreenToolView(preview: preview)
                    Divider()
                    DesktopVisibilityToolView(preview: preview)
                    Divider()
                    CommonRepairToolView(preview: preview)
                    Divider()
                    WiFiLowLatencyToolView(preview: preview)
                    Divider()
                    FanControlToolView(preview: preview)
                    Divider()
                    BatteryChargeLimitToolView(preview: preview)
                    Divider()
                    PrivacyAlertToolView(preview: preview)
                    Divider()
                    Text("以下系统工具尚未接入。")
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

    private var rows: [ChecklistRow] {
        [
            ChecklistRow(title: "维护任务与结果报告", description: "逐项说明可执行的维护动作与读取结果，暂不运行。"),
            ChecklistRow(title: "硬件助手安装与移除", description: "风扇与充电控制已通过固定助手协议接入；助手安装与移除尚未接入。"),
            ChecklistRow(title: "合盖与快捷键", description: "保持常亮与清洁屏幕已接入；合盖防睡眠与快捷键尚未接入。"),
            ChecklistRow(title: "外接显示器工具", description: "桌面隐藏已接入；外屏开关与外屏亮度音量尚未接入。")
        ]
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
