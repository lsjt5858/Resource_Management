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
                    DisplayPowerToolView(preview: preview)
                    Divider()
                    ExternalDisplayControlToolView(preview: preview)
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
            ChecklistRow(title: "合盖防睡眠", description: "保持常亮与清洁屏幕已接入；合盖防睡眠需管理员权限尚未接入。")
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
