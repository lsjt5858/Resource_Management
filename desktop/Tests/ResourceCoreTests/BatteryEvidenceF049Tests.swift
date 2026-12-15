import Foundation
@testable import ResourceCore
import Testing

// F049 · 电池与功率流向证据模型。独立 fixtures：只解码状态快照 JSON，不访问
// 电池设置、不调用硬件探针、不读取宿主电源信息。

private func f049Evidence(_ json: String) throws -> BatteryEvidence {
    try JSONDecoder().decode(BatteryEvidence.self, from: Data(json.utf8))
}

@Test func f049SnapshotCarriesBatteryAndPowerEvidence() throws {
    let evidence = try f049Evidence(#"""
        {"health_score":84,"cpu":{"usage":32},
         "batteries":[{"percent":87.5,"status":"Charging","time_left":"2:15",
                       "health":"Normal","cycle_count":12,"capacity":97}],
         "thermal":{"battery_temp":31.2,"system_power":12.4,"adapter_power":96,
                    "battery_power":-8.2}}
        """#)
    let row = try #require(evidence.batteries?.first)
    #expect(row.percent == 87.5)
    #expect(row.status == "Charging")
    #expect(row.timeLeft == "2:15")
    #expect(row.health == "Normal")
    #expect(row.cycleCount == 12)
    #expect(row.capacity == 97)
    #expect(evidence.power.batteryTempCelsius == 31.2)
    #expect(evidence.power.systemPowerWatts == 12.4)
    #expect(evidence.power.adapterPowerWatts == 96)
    #expect(evidence.power.batteryPowerWatts == -8.2)
    #expect(evidence.power.direction == .charging)
}

@Test(arguments: [
    #"{}"#,
    #"{"batteries":null}"#,
    #"{"batteries":{}}"#,
    #"{"batteries":"yes"}"#,
    #"{"batteries":[null,42,"x",{"percent":false}]}"#,
])
func f049UnavailableListStaysUnavailable(_ json: String) throws {
    let evidence = try f049Evidence(json)
    #expect(evidence.batteries == nil)
}

@Test func f049ExplicitEmptyListDoesNotProveAbsentHardware() throws {
    let evidence = try f049Evidence(#"{"batteries":[]}"#)
    #expect(evidence.batteries?.isEmpty == true)
    #expect(evidence.power.batteryPowerWatts == nil)
}

@Test func f049PlaceholderZeroesAreNotReadings() throws {
    let evidence = try f049Evidence(#"""
        {"batteries":[
            {"percent":0,"status":"Unknown","time_left":"","health":"","cycle_count":0,"capacity":0},
            {"percent":40,"status":"","time_left":"0:00","health":"  ","cycle_count":0,"capacity":0}
        ]}
        """#)
    let rows = try #require(evidence.batteries)
    try #require(rows.count == 2)
    // 区间内的 0% 是实测零；其余占位零/空串不上升为读数。
    #expect(rows[0].percent == 0)
    #expect(rows[0].status == nil)
    #expect(rows[0].timeLeft == nil)
    #expect(rows[0].health == nil)
    #expect(rows[0].cycleCount == nil)
    #expect(rows[0].capacity == nil)
    #expect(rows[1].percent == 40)
    #expect(rows[1].status == nil)
    #expect(rows[1].timeLeft == nil)
    #expect(rows[1].health == nil)
    #expect(rows[1].cycleCount == nil)
    #expect(rows[1].capacity == nil)
}

@Test func f049OutOfRangeFieldsDropIndividually() throws {
    let evidence = try f049Evidence(#"""
        {"batteries":[
            {"percent":101,"status":"Discharging","cycle_count":-3,"capacity":101},
            {"percent":-2,"status":"AC Power","cycle_count":100001,"capacity":0},
            {"percent":1e9999,"status":"AC Power"}
        ]}
        """#)
    let rows = try #require(evidence.batteries)
    try #require(rows.count == 3)
    #expect(rows[0].percent == nil)
    #expect(rows[0].status == "Discharging")
    #expect(rows[0].cycleCount == nil)
    #expect(rows[0].capacity == nil)
    #expect(rows[1].percent == nil)
    #expect(rows[1].status == "AC Power")
    #expect(rows[1].cycleCount == nil)
    #expect(rows[1].capacity == nil)
    // 非有限数值置 nil，行内其它字段保留。
    #expect(rows[2].percent == nil)
    #expect(rows[2].status == "AC Power")
}

@Test func f049RowWithNoUsableReadingIsDropped() throws {
    let evidence = try f049Evidence(#"""
        {"batteries":[
            {"percent":101,"capacity":0,"cycle_count":0},
            {"status":"Discharging"}
        ]}
        """#)
    let rows = try #require(evidence.batteries)
    #expect(rows.map(\.status) == ["Discharging"])
}

@Test func f049MalformedRowsAndThermalDegradeIndependently() throws {
    let evidence = try f049Evidence(#"""
        {"health_score":84,"cpu":{"usage":32},
         "batteries":[null,"noise",42,{"status":47},
                      {"percent":55,"status":"Charging","health":"Good"}],
         "thermal":"nope"}
        """#)
    let rows = try #require(evidence.batteries)
    #expect(rows.map(\.percent) == [55])
    #expect(rows.map(\.status) == ["Charging"])
    #expect(rows.map(\.health) == ["Good"])
    // thermal 不是对象：功率各字段 nil，不抛出、不影响电池行。
    #expect(evidence.power.batteryTempCelsius == nil)
    #expect(evidence.power.systemPowerWatts == nil)
    #expect(evidence.power.adapterPowerWatts == nil)
    #expect(evidence.power.batteryPowerWatts == nil)
    #expect(evidence.power.direction == nil)

    let missing = try f049Evidence(#"{"batteries":[{"percent":50}],"thermal":null}"#)
    #expect(missing.power.batteryPowerWatts == nil)

    let arrayThermal = try f049Evidence(#"{"thermal":[]}"#)
    #expect(arrayThermal.power.systemPowerWatts == nil)
}

@Test func f049DirectionFollowsSignedBatteryPower() throws {
    let charging = try f049Evidence(#"{"thermal":{"battery_power":-12.3}}"#)
    #expect(charging.power.direction == .charging)
    let discharging = try f049Evidence(#"{"thermal":{"battery_power":12.3}}"#)
    #expect(discharging.power.direction == .discharging)
    let missing = try f049Evidence(#"{"thermal":{}}"#)
    #expect(missing.power.direction == nil)
}

@Test func f049PowerFlowDefendsZeroAndNonFiniteDirectly() {
    let nanFlow = BatteryPowerFlow(
        batteryTempCelsius: nil, systemPowerWatts: nil,
        adapterPowerWatts: nil, batteryPowerWatts: .nan)
    #expect(nanFlow.batteryPowerWatts == nil)
    #expect(nanFlow.direction == nil)

    let zeroFlow = BatteryPowerFlow(
        batteryTempCelsius: nil, systemPowerWatts: nil,
        adapterPowerWatts: nil, batteryPowerWatts: 0)
    #expect(zeroFlow.batteryPowerWatts == nil)
    #expect(zeroFlow.direction == nil)

    let infinite = BatteryPowerFlow(
        batteryTempCelsius: nil, systemPowerWatts: .infinity,
        adapterPowerWatts: nil, batteryPowerWatts: nil)
    #expect(infinite.systemPowerWatts == nil)
}

@Test func f049PowerRangeBoundsAreEnforced() throws {
    let valid = try f049Evidence(#"""
        {"thermal":{"battery_temp":31.2,"system_power":12.4,"adapter_power":96,"battery_power":-8.2}}
        """#)
    #expect(valid.power.batteryTempCelsius == 31.2)
    #expect(valid.power.systemPowerWatts == 12.4)
    #expect(valid.power.adapterPowerWatts == 96)
    #expect(valid.power.batteryPowerWatts == -8.2)

    let zeroes = try f049Evidence(#"""
        {"thermal":{"battery_temp":0,"system_power":0,"adapter_power":0,"battery_power":0}}
        """#)
    #expect(zeroes.power.batteryTempCelsius == nil)
    #expect(zeroes.power.systemPowerWatts == nil)
    #expect(zeroes.power.adapterPowerWatts == nil)
    #expect(zeroes.power.batteryPowerWatts == nil)

    let tooHigh = try f049Evidence(#"""
        {"thermal":{"battery_temp":150,"system_power":1200,"adapter_power":-5,"battery_power":250}}
        """#)
    #expect(tooHigh.power.batteryTempCelsius == nil)
    #expect(tooHigh.power.systemPowerWatts == nil)
    #expect(tooHigh.power.adapterPowerWatts == nil)
    #expect(tooHigh.power.batteryPowerWatts == nil)

    let tooLow = try f049Evidence(#"{"thermal":{"battery_power":-250}}"#)
    #expect(tooLow.power.batteryPowerWatts == nil)
}

@Test func f049StatusFragmentsAreNotReadings() throws {
    let evidence = try f049Evidence(#"""
        {"batteries":[
            {"status":"AC Power"},{"status":"Discharging"},{"status":"Charging"},
            {"status":"not"},{"status":"no"},{"status":"n/a"},
            {"status":" unknown "},{"status":""},{"status":"   "}
        ]}
        """#)
    let rows = try #require(evidence.batteries)
    // 孤立碎片词与占位状态没有可用读数，不入列。
    #expect(rows.map(\.status) == ["AC Power", "Discharging", "Charging"])
}

@Test func f049TimeLeftKeepsOnlyDurationTokens() throws {
    let evidence = try f049Evidence(#"""
        {"batteries":[
            {"percent":80,"time_left":"4:30"},
            {"percent":70,"time_left":"12:05"},
            {"percent":60,"time_left":"no"},
            {"percent":50,"time_left":"estimate"},
            {"percent":40,"time_left":"0:00"},
            {"percent":30,"time_left":""}
        ]}
        """#)
    let rows = try #require(evidence.batteries)
    #expect(rows.map(\.timeLeft) == ["4:30", "12:05", nil, nil, nil, nil])
}

// Round4 · 可选电流/外接标志解码：经核验的 0 mA 保留，缺失仍为 nil。
@Test func f049CurrentAndConnectorFlagsDecodeOnlyVerifiedReadings() throws {
    let evidence = try f049Evidence(#"""
        {"batteries":[{"percent":100,"current_ma":0,"external_connected":true,
                       "external_charge_capable":true}]}
        """#)
    let row = try #require(evidence.batteries?.first)
    #expect(row.currentMA == 0)
    #expect(row.externalConnected == true)
    #expect(row.externalChargeCapable == true)

    let absent = try f049Evidence(#"""
        {"batteries":[{"percent":50}]}
        """#)
    let absentRow = try #require(absent.batteries?.first)
    #expect(absentRow.currentMA == nil)
    #expect(absentRow.externalConnected == nil)
    #expect(absentRow.externalChargeCapable == nil)
}

// Round4d · 辅助供电在独立可信供电证据落地前保持未知（false）。批准口径要求
// 外接 + 放电 + 供电证据三者齐备；system_power 口径未指认、adapter_power 是铭牌
// 值，都不构成供电证据。外接标志 + 放电本身不证明外接正功率。
@Test func f049AssistingStaysUnknownWithoutSupplyEvidence() throws {
    // 反例：外接 true + 17W 电池放电 + 无独立输入/供电佐证 → 仍不判辅助。
    let noSupply = #"""
        {"batteries":[{"percent":62,"external_connected":true}],
         "thermal":{"adapter_power":90,"battery_power":17.0}}
        """#
    let counterexample = try f049Evidence(noSupply)
    #expect(counterexample.isAssistingWithExternalPower == false)

    // system_power 存在但来源口径未指认，也不充当供电证据。
    let ambiguousSystem = try f049Evidence(#"""
        {"batteries":[{"external_connected":true}],
         "thermal":{"system_power":20.0,"adapter_power":90,"battery_power":17.0}}
        """#)
    #expect(ambiguousSystem.isAssistingWithExternalPower == false)

    // 插电但在充电（负电池瓦），方向不是放电。
    let charging = try f049Evidence(#"""
        {"batteries":[{"external_connected":true}],
         "thermal":{"system_power":12.4,"adapter_power":96,"battery_power":-8.2}}
        """#)
    #expect(charging.isAssistingWithExternalPower == false)

    // 外接标志缺失，即便有放电功率也不判辅助。
    let noConnector = try f049Evidence(#"""
        {"batteries":[{"percent":50}],
         "thermal":{"system_power":12.0,"battery_power":5.0}}
        """#)
    #expect(noConnector.isAssistingWithExternalPower == false)

    // 未外接，即便整机功耗大于放电也不判辅助供电。
    let onBattery = try f049Evidence(#"""
        {"batteries":[{"external_connected":false}],
         "thermal":{"system_power":12.0,"battery_power":5.0}}
        """#)
    #expect(onBattery.isAssistingWithExternalPower == false)

    // 外接但电池功率缺失（方向未知），不冒充放电辅助。
    let noDischarge = try f049Evidence(#"""
        {"batteries":[{"external_connected":true}],
         "thermal":{"adapter_power":90}}
        """#)
    #expect(noDischarge.isAssistingWithExternalPower == false)
}
