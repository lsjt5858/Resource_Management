import Foundation

// F049 · 电池与功率流向只读证据核心模型。
//
// 解码契约对齐 Go `cmd/status` 状态快照的既有 JSON：顶层 `batteries` 数组与
// `thermal` 对象。本模型只做只读复核与口径归类，不打开电池系统设置、不请求
// 权限、不改系统、不触发升级，也不采集新的硬件读数。
//
// 口径约束（来自 Go 采集侧）：
// - `BatteryStatus` 各字段没有 `omitempty`，缺读数时 Go 落零值或空串。Swift 侧
//   必须把占位零/空串与实测值分开：`cycle_count == 0`、`capacity == 0`、
//   `health == ""`、`status == ""`/`"Unknown"`、`time_left == ""`/`"0:00"`
//   一律视为无读数，不补零、不推断健康或续航。
// - `percent` 在 macOS 行只有 pmset 百分比解析成功才会入列；解析失败的占位零
//   与真实低电零无法从 JSON 区分，因此仅在 0...100 有限区间内保留，区间内的
//   0 按实测 0% 处理。
// - `thermal` 各功率字段同样非 omitempty，缺采集时为 0。0 与真实待机零瓦
//   无法区分，本模型把 0 一律归为无读数；超出 Go 采集侧量程的数值判无效，
//   仅该字段置 nil，不拖垮同行其它读数或快照其它指标。
// - 充电/放电方向只在 `battery_power` 为有效带符号读数时按符号判定（负值
//   充电、正值放电，与 Go 注释一致）；读数缺失或无效时方向为 nil，不凭
//   `status` 文案或适配器零瓦反推电源来源。适配器是否接入也不从
//   `adapter_power == 0` 推断。
//
// 数组容错：Go 正常产出的数组元素都是同构对象；脏输入（非对象元素、字段类型
// 不符、整行全占位）只丢弃该元素，不拖垮同数组其它好行。被丢弃的行计数保留，
// 用于区分「显式空数组」与「数组存在但全被丢弃」；坏行绝不补成 0 读数。行序
// 保持快照原序，序号只是展示位次，不推断主/副电池等物理身份。

/// 电池功率方向。只有存在有效带符号功率读数时才可判定。
public enum BatteryPowerDirection: Sendable, Equatable {
    /// `battery_power < 0`：电池在充电。
    case charging
    /// `battery_power > 0`：电池在放电。
    case discharging
}

/// `batteries[]` 中的一行电池读数。所有字段可选；`nil` 表示该字段无可用读数，
/// 不是实测零，也不是采集失败结论。
public struct BatteryRow: Sendable, Equatable {
    /// 电量百分比，有限且落在 0...100；区间内的 0 是实测 0%。
    public let percent: Double?
    /// Go 报告的电源状态原文；空串、`Unknown` 以及 pmset 短语被截断后的孤立
    /// 碎片词（如 `not`、`no`）为占位，置 nil。
    public let status: String?
    /// 剩余续航；只保留 `m:ss` 形态的时长文案，`""`、`"0:00"` 与估算短语
    /// 碎片（如 `no`、`estimate`）置 nil。
    public let timeLeft: String?
    /// 电池状况原文（如 `Normal`/`Good`/`Check Battery`）；空串为无读数。
    public let health: String?
    /// 循环次数；Go 以 0 表示未取到，仅保留正整数。
    public let cycleCount: Int?
    /// 最大容量百分比；Go 以 0 表示未取到，保留 1...100。
    public let capacity: Int?
    /// 带符号电流（mA）；Go 仅在注册表给出有效读数时写入，经核验的 0 mA
    /// 按实测 0 保留。nil 表示传感器缺失/不可解析，绝不把「未充电」当作 0 mA。
    public let currentMA: Double?
    /// 是否外接电源；Go 仅在 Yes/No 标志核验后写入。nil 表示标志未读到，
    /// 不等同于未接入。
    public let externalConnected: Bool?
    /// 外接口是否可充电；口径同上，nil 为未读到。
    public let externalChargeCapable: Bool?

    /// 该行是否携带至少一项可用读数；全为占位/无效时不入列。
    public var hasEvidence: Bool {
        percent != nil || status != nil || timeLeft != nil ||
            health != nil || cycleCount != nil || capacity != nil ||
            currentMA != nil || externalConnected != nil ||
            externalChargeCapable != nil
    }
}

/// 电池列表解析状态。把「列表不可用」「显式空数组」「保留到好行」「数组存在但
/// 全被丢弃」分开，避免把全坏数组误判成未取得列表，也不把坏行补成 0 读数。
public enum BatteryListState: Sendable, Equatable {
    /// 键缺失、`null`、非数组或整体格式异常：列表不可用，观测计数为 nil。
    case unavailable
    /// 响应明确给了空数组 `[]`；不证明探针成功，也不证明本机无电池。
    case empty
    /// 数组中保留了至少一条好行。
    case retained
    /// 数组存在，但每条都是坏行或整行全占位，无一保留；不据此判断本机无电池。
    case allDropped
}

/// `thermal` 段中与电池/功率流向相关的读数。温控风扇、CPU/GPU 温度属于 F048
/// 范围，本模型不读取、不保留。
public struct BatteryPowerFlow: Sendable, Equatable {
    /// 电池温度（摄氏度）；Go 仅在 >0 时写入，量程外或缺失置 nil。
    public let batteryTempCelsius: Double?
    /// 整机功耗（瓦）；Go 量程 [0, 1000)，缺失/零值/越界置 nil。
    public let systemPowerWatts: Double?
    /// 适配器额定功率（瓦）；Go 仅在 >0 时写入，不据此推断适配器是否接入。
    public let adapterPowerWatts: Double?
    /// 电池充放电功率（瓦）；正值放电、负值充电，Go 量程 (-200, 200)。
    public let batteryPowerWatts: Double?

    // 构造入口不公开：解码侧完成量程与有限性校验，避免外部直构造把 0 / NaN
    // 带入方向判定。方向计算处再做一次防守。
    init(
        batteryTempCelsius: Double?,
        systemPowerWatts: Double?,
        adapterPowerWatts: Double?,
        batteryPowerWatts: Double?
    ) {
        self.batteryTempCelsius = Self.temperature(batteryTempCelsius)
        self.systemPowerWatts = Self.systemPower(systemPowerWatts)
        self.adapterPowerWatts = Self.adapterPower(adapterPowerWatts)
        self.batteryPowerWatts = Self.batteryPower(batteryPowerWatts)
    }

    /// 方向仅由有效电池功率读数的符号得出；非有限、零值或缺失时为 nil。
    public var direction: BatteryPowerDirection? {
        guard let watts = batteryPowerWatts, watts.isFinite, watts != 0 else { return nil }
        return watts < 0 ? .charging : .discharging
    }

    fileprivate static func decode(from fields: KeyedDecodingContainer<BatteryEvidence.CodingKeys>) -> BatteryPowerFlow {
        guard let thermal = try? fields.nestedContainer(keyedBy: ThermalCodingKeys.self, forKey: .thermal) else {
            return BatteryPowerFlow(batteryTempCelsius: nil, systemPowerWatts: nil, adapterPowerWatts: nil, batteryPowerWatts: nil)
        }
        return BatteryPowerFlow(
            batteryTempCelsius: try? thermal.decodeIfPresent(Double.self, forKey: .batteryTemp),
            systemPowerWatts: try? thermal.decodeIfPresent(Double.self, forKey: .systemPower),
            adapterPowerWatts: try? thermal.decodeIfPresent(Double.self, forKey: .adapterPower),
            batteryPowerWatts: try? thermal.decodeIfPresent(Double.self, forKey: .batteryPower)
        )
    }

    private enum ThermalCodingKeys: String, CodingKey {
        case batteryTemp = "battery_temp"
        case systemPower = "system_power"
        case adapterPower = "adapter_power"
        case batteryPower = "battery_power"
    }

    // 电池温度合理区间 -40...100 °C；Go 只写入 >0 的值，0 按无读数处理。
    private static func temperature(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0, value <= 100 else { return nil }
        return value
    }

    // 整机功耗 0...1000 W（Go 上限 1000000 mW）；0 无法与未采集区分，置 nil。
    private static func systemPower(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0, value < 1000 else { return nil }
        return value
    }

    // 适配器额定功率只采信 >0；不凭零值判断适配器接入状态。
    private static func adapterPower(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0, value < 1000 else { return nil }
        return value
    }

    // 电池功率开区间 (-200, 200) W；0 无法与未采集区分，按无读数处理。
    private static func batteryPower(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value != 0, value > -200, value < 200 else { return nil }
        return value
    }
}

/// F049 证据入口。可直接从状态快照顶层 Decoder 初始化，后续接入
/// `Snapshot.init(from:)` 时无需复制字段：`BatteryEvidence(from: decoder)`。
public struct BatteryEvidence: Decodable, Sendable, Equatable {
    /// 兼容旧读取：只有显式空数组返回 []；不可用或全丢弃返回 nil，由 listState 区分。
    /// 保留行遵从快照原序，不附加主/副电池等物理身份。
    public let batteries: [BatteryRow]?
    /// 列表解析状态：不可用 / 显式空 / 保留好行 / 全被丢弃。
    public let listState: BatteryListState
    /// 数组中观测到的元素总数（含坏行与全占位行）；列表不可用时为 nil。
    public let listedRowCount: Int?
    /// 被丢弃的坏行/全占位行数；列表不可用时为 nil。
    public let droppedRowCount: Int?
    /// 功率流向读数；`thermal` 缺失/`null`/格式异常时各字段均为 nil。
    public let power: BatteryPowerFlow

    fileprivate enum CodingKeys: String, CodingKey { case batteries, thermal }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let list = Self.decodeBatteries(fields)
        batteries = list.rows
        listState = list.state
        listedRowCount = list.listed
        droppedRowCount = list.dropped
        power = BatteryPowerFlow.decode(from: fields)
    }

    private struct DecodedList {
        let rows: [BatteryRow]?
        let state: BatteryListState
        let listed: Int?
        let dropped: Int?
    }

    /// 辅助供电判定（当前保持未知 false）。批准口径要求三证据齐备：明确外接 +
    /// 电池放电 + 独立可信的供电证据；仅「外接标志 true + 电池放电」不证明外接正
    /// 功率。现有快照中没有语义独立、可核验的适配器侧正输入佐证：`system_power`
    /// 来源口径未指认（可能是适配器侧输入，也可能是整机消耗），`adapter_power` 是
    /// 铭牌额定值，均不构成供电证据。来源标注字段获批前，本判定一律返回
    /// false=未知；`system_power` 的解码与展示口径维持不变，不据此反推补足。
    public var isAssistingWithExternalPower: Bool {
        return false
    }

    private static func decodeBatteries(_ fields: KeyedDecodingContainer<CodingKeys>) -> DecodedList {
        guard var list = try? fields.nestedUnkeyedContainer(forKey: .batteries) else {
            return DecodedList(rows: nil, state: .unavailable, listed: nil, dropped: nil)
        }
        if list.isAtEnd {
            return DecodedList(rows: [], state: .empty, listed: 0, dropped: 0)
        }
        var rows: [BatteryRow] = []
        var observed = 0
        var dropped = 0
        while !list.isAtEnd, let element = try? list.superDecoder() {
            observed += 1
            guard let row = BatteryRow.decode(from: element) else {
                dropped += 1
                continue
            }
            if row.hasEvidence {
                rows.append(row)
            } else {
                dropped += 1
            }
        }
        if rows.isEmpty {
            return DecodedList(rows: nil, state: .allDropped, listed: observed, dropped: dropped)
        }
        return DecodedList(rows: rows, state: .retained, listed: observed, dropped: dropped)
    }
}

extension BatteryRow {
    fileprivate static func decode(from decoder: any Decoder) -> BatteryRow? {
        guard let fields = try? decoder.container(keyedBy: CodingKeys.self) else { return nil }
        return BatteryRow(
            percent: Self.percent(try? fields.decodeIfPresent(Double.self, forKey: .percent)),
            status: Self.status(try? fields.decodeIfPresent(String.self, forKey: .status)),
            timeLeft: Self.timeLeft(try? fields.decodeIfPresent(String.self, forKey: .timeLeft)),
            health: Self.health(try? fields.decodeIfPresent(String.self, forKey: .health)),
            cycleCount: Self.cycleCount(try? fields.decodeIfPresent(Int.self, forKey: .cycleCount)),
            capacity: Self.capacity(try? fields.decodeIfPresent(Int.self, forKey: .capacity)),
            currentMA: Self.currentMA(try? fields.decodeIfPresent(Double.self, forKey: .currentMA)),
            externalConnected: try? fields.decodeIfPresent(Bool.self, forKey: .externalConnected),
            externalChargeCapable: try? fields.decodeIfPresent(Bool.self, forKey: .externalChargeCapable)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case percent, status, timeLeft = "time_left", health, cycleCount = "cycle_count", capacity
        case currentMA = "current_ma", externalConnected = "external_connected",
             externalChargeCapable = "external_charge_capable"
    }

    private static func percent(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value >= 0, value <= 100 else { return nil }
        return value
    }

    // pmset 状态只取百分比后紧邻的一个词；"not charging" 这类短语被截断成
    // 孤立碎片词，连同空串与 Unknown 一起按占位处理。
    private static func status(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix(";") { trimmed.removeLast() }
        guard !trimmed.isEmpty else { return nil }
        switch trimmed.lowercased() {
        case "unknown", "not", "no", "n/a", "nil", "null", "none": return nil
        default: return trimmed
        }
    }

    // pmset 报告的时长为小时:分钟；估算短语、占位零与越界分钟不是读数。
    private static func timeLeft(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "0:00" else { return nil }
        let duration = /^[0-9]{1,3}:[0-5][0-9]$/
        guard trimmed.wholeMatch(of: duration) != nil else { return nil }
        return trimmed
    }

    private static func health(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // Go 的 IORegistry 回路把循环次数上限卡在 100000；0 是未取到占位。
    private static func cycleCount(_ value: Int?) -> Int? {
        guard let value, value > 0, value < 100_000 else { return nil }
        return value
    }

    private static func capacity(_ value: Int?) -> Int? {
        guard let value, value >= 1, value <= 100 else { return nil }
        return value
    }

    // Signed milliamps: retain a verified 0, reject non-finite and out-of-range
    // readings. The sign (discharge/charge direction) is read by the power-flow
    // section, not inferred here.
    private static func currentMA(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > -100_000, value < 100_000 else { return nil }
        return value
    }
}
