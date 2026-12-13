import ResourceCore
import SwiftUI

enum AlertPreferencesF070 {
    static let diskKey = "statusAlerts.disk"
    static let accessoriesKey = "statusAlerts.accessories"
}

struct StatusAlertsF070View: View {
    let alerts: SnapshotAlertsF070
    let preview: Bool
    @AppStorage(AlertPreferencesF070.diskKey) private var diskEnabled = true
    @AppStorage(AlertPreferencesF070.accessoriesKey) private var accessoriesEnabled = true

    var body: some View {
        let remaining = preview || diskEnabled ? alerts.rootRemainingBytes : nil
        let accessories = preview || accessoriesEnabled ? alerts.accessories : []
        if remaining != nil || !accessories.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                Label("此快照中的提醒", systemImage: "exclamationmark.triangle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                    .accessibilityAddTraits(.isHeader)
                if let remaining {
                    Text("启动卷空间不足：按快照容量与已用计算，余量 \(AuxiliaryFormat.bytes(remaining))。")
                        .accessibilityIdentifier("status.alerts.lowDisk")
                }
                ForEach(Array(accessories.enumerated()), id: \.offset) { index, accessory in
                    let readings = accessory.readings.map {
                        "\(AccessoryBatteryLabels.component($0.component)) \($0.percent)%"
                    }.joined(separator: "、")
                    Text("\(accessory.name) 电量低：\(readings)")
                        .accessibilityIdentifier("status.alerts.accessory.\(index)")
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

struct StatusAlertSettingsF070: View {
    let preview: Bool
    @AppStorage(AlertPreferencesF070.diskKey) private var diskEnabled = true
    @AppStorage(AlertPreferencesF070.accessoriesKey) private var accessoriesEnabled = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("状态页提醒")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Toggle("启动卷空间不足", isOn: preview ? .constant(true) : $diskEnabled)
            Toggle("蓝牙配件电量低", isOn: preview ? .constant(true) : $accessoriesEnabled)
            Text("只在状态页根据已读取的快照显示提醒。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(preview)
    }
}
