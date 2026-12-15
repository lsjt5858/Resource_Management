import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

// F049 · 电池四态与功率流向展示判据。离屏构造视图，不激活应用、不读取宿主指标。
// 不可用 / 显式空 / 全丢弃 / 保留好行互不折叠；方向只由有效带符号电池功率判定，
// 缺读数不凭状态文案或适配器零瓦反推。

private func snapshot(_ json: String) throws -> Snapshot {
    try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
}

@Suite struct BatteryEvidenceContentF049Tests {

    @Test func unavailableAndEmptyStayDistinct() throws {
        #expect(try snapshot(#"{}"#).batteryEvidence.listState == .unavailable)
        #expect(try snapshot(#"{"batteries":null}"#).batteryEvidence.listState == .unavailable)
        #expect(try snapshot(#"{"batteries":[]}"#).batteryEvidence.listState == .empty)
    }

    @Test func droppedPlaceholderRowIsNotReportedAsEmpty() throws {
        let evidence = try snapshot(#"{"batteries":[{"status":"Unknown","time_left":"0:00","health":"","cycle_count":0,"capacity":0}]}"#).batteryEvidence
        #expect(evidence.listState == .allDropped)
        #expect(evidence.batteries == nil)
    }

    @Test func retainedRowKeepsIndependentReadings() throws {
        let evidence = try snapshot(#"""
            {"batteries":[{"percent":80,"status":"Charging","time_left":"2:10","health":"Normal","cycle_count":123,"capacity":91}],
             "thermal":{"battery_power":-12,"system_power":30.5,"adapter_power":96,"battery_temp":31.2}}
            """#).batteryEvidence
        #expect(evidence.listState == .retained)
        let row = try #require(evidence.batteries?.first)
        #expect(row.percent == 80)
        #expect(row.status == "Charging")
        #expect(row.timeLeft == "2:10")
        #expect(row.health == "Normal")
        #expect(row.cycleCount == 123)
        #expect(row.capacity == 91)
        #expect(evidence.power.direction == .charging)
        #expect(evidence.power.batteryPowerWatts == -12)
        #expect(evidence.power.systemPowerWatts == 30.5)
        #expect(evidence.power.adapterPowerWatts == 96)
        #expect(evidence.power.batteryTempCelsius == 31.2)
    }

    @Test func dischargeDirectionComesOnlyFromPositiveBatteryPower() throws {
        let evidence = try snapshot(#"{"batteries":[{"percent":42}],"thermal":{"battery_power":8.4}}"#).batteryEvidence
        #expect(evidence.power.direction == .discharging)
        #expect(BatteryEvidenceLabels.direction(.discharging) == "放电中")
        #expect(BatteryEvidenceLabels.direction(.charging) == "充电中")
    }

    @Test func missingPowerDirectionStaysUnverified() throws {
        let evidence = try snapshot(#"{"batteries":[{"percent":42}]}"#).batteryEvidence
        #expect(evidence.power.direction == nil)
        #expect(BatteryEvidenceLabels.direction(nil) == "功率方向未核验")
        #expect(evidence.power.batteryPowerWatts == nil)
        #expect(evidence.power.systemPowerWatts == nil)
        #expect(evidence.power.adapterPowerWatts == nil)
        #expect(evidence.power.batteryTempCelsius == nil)
    }

    @Test func adapterZeroDoesNotProveAdapterConnected() throws {
        let evidence = try snapshot(#"{"thermal":{"adapter_power":0,"battery_power":0}}"#).batteryEvidence
        #expect(evidence.power.adapterPowerWatts == nil)
        #expect(evidence.power.batteryPowerWatts == nil)
        #expect(evidence.power.direction == nil)
    }

    @MainActor @Test func viewBuildsForEveryStateWithoutHostRead() throws {
        let unavailable = try snapshot(#"{}"#)
        let empty = try snapshot(#"{"batteries":[]}"#)
        let dropped = try snapshot(#"{"batteries":[{"status":"Unknown"}]}"#)
        let sample = try snapshot(#"{"batteries":[{"percent":80,"status":"Charging"}],"thermal":{"battery_power":-12}}"#)
        _ = BatteryEvidenceContent(evidence: unavailable.batteryEvidence)
        _ = BatteryEvidenceContent(evidence: empty.batteryEvidence)
        _ = BatteryEvidenceContent(evidence: dropped.batteryEvidence)
        _ = BatteryEvidenceContent(evidence: sample.batteryEvidence)
    }
}
