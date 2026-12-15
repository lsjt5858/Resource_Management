import ResourceCore
import SwiftUI

// F049 · 电池四态列表与功率流向展示组件。
//
// 只渲染快照既有 `BatteryEvidence` 读数：不打开电池系统设置、不请求权限、不改系统、
// 不触发升级，也不采集新的硬件读数。列表四态（不可用 / 显式空 / 保留好行 / 全被丢弃）
// 分行呈现，互不折叠；坏行不补 0 读数。功率方向只在有效带符号电池功率下判定，读数
// 缺失或无效时方向为「未核验」，不凭状态文案或适配器零瓦反推电源来源。

struct BatteryEvidenceContent: View {
    let evidence: BatteryEvidence

    private var powerHasReading: Bool {
        evidence.power.batteryTempCelsius != nil || evidence.power.systemPowerWatts != nil ||
        evidence.power.adapterPowerWatts != nil || evidence.power.batteryPowerWatts != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch evidence.listState {
            case .unavailable:
                stateNote("未取得电池读数")
            case .empty:
                stateNote("未发现已记录的电池")
            case .allDropped:
                stateNote("电池读数不可用")
            case .retained:
                let rows = evidence.batteries ?? []
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    BatteryRowView(row: row)
                }
            }
            if evidence.listState == .retained || powerHasReading {
                BatteryPowerSection(power: evidence.power)
            }
            if evidence.isAssistingWithExternalPower {
                Text("外接供电 · 电池补电").font(.caption).foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder private func stateNote(_ text: String) -> some View {
        if powerHasReading {
            Text(text).font(.callout).foregroundStyle(.secondary)
        } else {
            Text("\(text) · 功率未取得读数").font(.callout).foregroundStyle(.secondary)
        }
    }
}

/// 展示标签判据（机器可读，便于离屏回归）。
enum BatteryEvidenceLabels {
    static func direction(_ direction: BatteryPowerDirection?) -> String {
        switch direction {
        case .charging: return "充电中"
        case .discharging: return "放电中"
        case nil: return "功率方向未核验"
        }
    }

    static func watts(_ value: Double) -> String {
        "\(abs(value).formatted(.number.precision(.fractionLength(0...1)))) W"
    }

    static func percent(_ value: Double?) -> String {
        guard let percent = value else { return "电量未读取" }
        return "\(percent.formatted(.number.precision(.fractionLength(0...1))))%"
    }

    static func milliamps(_ value: Double) -> String {
        "\(value.formatted(.number.precision(.fractionLength(0)))) mA"
    }
}

private struct BatteryRowView: View {
    let row: BatteryRow

    private var details: [String] {
        var items: [String] = []
        if let timeLeft = row.timeLeft { items.append("剩余 \(timeLeft)") }
        if let health = row.health { items.append(health) }
        if let cycle = row.cycleCount { items.append("循环 \(cycle)") }
        if let capacity = row.capacity { items.append("容量 \(capacity)%") }
        if let current = row.currentMA { items.append("电流 \(BatteryEvidenceLabels.milliamps(current))") }
        if let connected = row.externalConnected { items.append(connected ? "外接电源" : "电池供电") }
        if row.externalChargeCapable == true { items.append("可外接充电") }
        return items
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(BatteryEvidenceLabels.percent(row.percent)).font(.callout.monospacedDigit())
                if let status = row.status {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
            }
            if !details.isEmpty {
                Text(details.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct BatteryPowerSection: View {
    let power: BatteryPowerFlow

    private var hasReading: Bool {
        power.batteryTempCelsius != nil || power.systemPowerWatts != nil ||
        power.adapterPowerWatts != nil || power.batteryPowerWatts != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if hasReading {
                Text(BatteryEvidenceLabels.direction(power.direction))
                    .font(.caption).foregroundStyle(.secondary)
                if let battery = power.batteryPowerWatts {
                    Text("电池功率 \(BatteryEvidenceLabels.watts(battery))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let system = power.systemPowerWatts {
                    Text("整机功耗 \(BatteryEvidenceLabels.watts(system))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let adapter = power.adapterPowerWatts {
                    Text("适配器 \(BatteryEvidenceLabels.watts(adapter))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let temp = power.batteryTempCelsius {
                    Text("温度 \(temp.formatted(.number.precision(.fractionLength(0...1)))) °C")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("功率：未取得读数").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
