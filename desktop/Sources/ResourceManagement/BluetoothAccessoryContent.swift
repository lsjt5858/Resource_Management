import ResourceCore
import SwiftUI

// F050 · 蓝牙配件整机与各分量电量的独立展示组件。
//
// 只渲染快照既有的 name / connected / battery 三个字段；不读取地址、序号或任何
// 宿主信息，也不从整机读数推断缺失分量。四类状态分行呈现、互不折叠：
// - `nil`：本轮没有可用配件列表（采集失败、旧版未携带或合同异常）；
// - `[]`：采集成功且明确没有配件记录；
// - 单配件 `battery == nil`：没有有效电量读数，不当作 0%；
// - 已核验的 0% 原样显示为 0%，与缺读数区分。
//
// 本组件不发起读取、不刷新快照；挂点由状态页统一接入。

struct BluetoothAccessoryContent: View {
    let accessories: [BluetoothAccessory]?

    private var list: AccessoryBatteryList { .init(accessories: accessories) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch list {
            case .unavailable:
                Text("未取得配件列表").font(.callout).foregroundStyle(.secondary)
            case .empty:
                Text("未发现已记录的蓝牙配件").font(.callout).foregroundStyle(.secondary)
            case .ready(let rows):
                ForEach(rows) { row in
                    AccessoryRow(row: row)
                }
            }
        }
    }
}

// MARK: - 展示判据（机器可读，便于离屏回归）

enum AccessoryBatteryList: Equatable {
    /// 列表不可用：没有可核验的配件清单。
    case unavailable
    /// 明确空列表：采集成功，零条记录。
    case empty
    /// 已取得配件行；每行的连接状态与电量读数独立判定。
    case ready([AccessoryBatteryRow])
}

struct AccessoryBatteryRow: Equatable, Identifiable {
    let id: Int
    let name: String
    let connection: AccessoryConnection
    let battery: AccessoryBattery
}

enum AccessoryConnection: Equatable {
    case connected
    case disconnected
    case unknown
}

enum AccessoryBattery: Equatable {
    /// 该行没有任何有效电量读数；不按 0% 展示。
    case missingReading
    case readings([AccessoryComponentReading])
}

struct AccessoryComponentReading: Equatable, Identifiable {
    let component: BluetoothAccessory.Component
    let percent: Int
    var id: BluetoothAccessory.Component { component }
}

extension AccessoryBatteryList {
    init(accessories: [BluetoothAccessory]?) {
        guard let accessories else {
            self = .unavailable
            return
        }
        guard !accessories.isEmpty else {
            self = .empty
            return
        }
        self = .ready(accessories.enumerated().map { index, accessory in
            AccessoryBatteryRow(
                id: index,
                name: accessory.name,
                connection: .init(accessory.connected),
                battery: accessory.battery.map { readings in
                    .readings(readings.map {
                        AccessoryComponentReading(component: $0.component, percent: $0.percent)
                    })
                } ?? .missingReading
            )
        })
    }
}

extension AccessoryConnection {
    init(_ connected: Bool?) {
        switch connected {
        case true: self = .connected
        case false: self = .disconnected
        case nil: self = .unknown
        }
    }
}

enum AccessoryBatteryLabels {
    static func component(_ component: BluetoothAccessory.Component) -> String {
        switch component {
        case .device: "整机"
        case .main: "Main"
        case .left: "左"
        case .right: "右"
        case .chargingCase: "充电盒"
        }
    }

    static func connection(_ state: AccessoryConnection) -> String {
        switch state {
        case .connected: "已连接"
        case .disconnected: "未连接"
        case .unknown: "连接状态未知"
        }
    }
}

// MARK: - 行视图

private struct AccessoryRow: View {
    let row: AccessoryBatteryRow

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.name).font(.callout).lineLimit(1)
                Text(AccessoryBatteryLabels.connection(row.connection))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 12)
            }
            switch row.battery {
            case .missingReading:
                Text("电量：未读取到读数")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .readings(let readings):
                ForEach(readings) { reading in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(AccessoryBatteryLabels.component(reading.component))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 12)
                        Text("\(reading.percent)%")
                            .font(.caption.monospacedDigit())
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
