import Foundation
@testable import ResourceCore
import Testing

// F049 第四轮回归 · 电池数组坏行容错与列表状态分立。
// 内存离屏夹具：只解码状态快照 JSON，不访问电池设置、不调用硬件探针、不读宿主
// 电源信息，不触发任何前台或真实充放电操作。
//
// 覆盖口径：
// - 单条坏行不吞掉同数组其它好行；好→坏→好排列下两条好行都保留；
// - 显式 `[]`、全坏数组、null/缺失/非数组三者状态分立；
// - 坏行计数可观测，但绝不补成 0 读数；
// - 行序保持快照原序，模型不附加主/副电池等物理身份。

private func decodeF049ListRetention(_ json: String) throws -> BatteryEvidence {
    try JSONDecoder().decode(BatteryEvidence.self, from: Data(json.utf8))
}

@Test func f049LeadingBadRowsDoNotSwallowTrailingGoodRow() throws {
    let evidence = try decodeF049ListRetention(#"""
        {"batteries":[null,"noise",42,{"status":47},{"percent":55,"status":"Charging","health":"Good"}]}
        """#)
    #expect(evidence.listState == .retained)
    let rows = try #require(evidence.batteries)
    #expect(rows.map(\.percent) == [55])
    #expect(evidence.listedRowCount == 5)
    #expect(evidence.droppedRowCount == 4)
}

@Test func f049GoodBadGoodKeepsBothGoodRowsInOrder() throws {
    let evidence = try decodeF049ListRetention(#"""
        {"batteries":[{"percent":60,"health":"Good"},"x",{"percent":40,"health":"Normal"}]}
        """#)
    #expect(evidence.listState == .retained)
    let rows = try #require(evidence.batteries)
    #expect(rows.map(\.percent) == [60, 40])
    // 行序即快照原序；模型只有可选读数字段，不出现主/副电池身份标记。
    #expect(rows.map(\.health) == ["Good", "Normal"])
    #expect(evidence.listedRowCount == 3)
    #expect(evidence.droppedRowCount == 1)
}

@Test func f049ExplicitEmptyListIsDistinctFromUnavailable() throws {
    let evidence = try decodeF049ListRetention(#"{"batteries":[]}"#)
    #expect(evidence.listState == .empty)
    #expect(evidence.batteries?.isEmpty == true)
    #expect(evidence.listedRowCount == 0)
    #expect(evidence.droppedRowCount == 0)
}

@Test func f049AllDroppedArrayIsNotUnavailableAndNotZeroFilled() throws {
    let evidence = try decodeF049ListRetention(#"""
        {"batteries":[null,42,"x",{"percent":false},{"status":"not"},{"status":"no"}]}
        """#)
    #expect(evidence.listState == .allDropped)
    // 坏行不补成 0% / 0 循环 / 空健康等占位读数：保留下来的行为空数组。
    #expect(evidence.batteries == nil)
    #expect(evidence.listedRowCount == 6)
    #expect(evidence.droppedRowCount == 6)
}

@Test(arguments: [
    #"{}"#,
    #"{"batteries":null}"#,
    #"{"batteries":{}}"#,
    #"{"batteries":"yes"}"#,
])
func f049MissingNullNonArrayStayUnavailable(_ json: String) throws {
    let evidence = try decodeF049ListRetention(json)
    #expect(evidence.listState == .unavailable)
    #expect(evidence.batteries == nil)
    #expect(evidence.listedRowCount == nil)
    #expect(evidence.droppedRowCount == nil)
}

@Test func f049DroppedCountSeparatesPlaceholderRowsFromRetained() throws {
    let evidence = try decodeF049ListRetention(#"""
        {"batteries":[
            {"status":"AC Power"},{"status":"Discharging"},{"status":"Charging"},
            {"status":"not"},{"status":"no"},{"status":"n/a"},
            {"status":" unknown "},{"status":""},{"status":"   "}
        ]}
        """#)
    #expect(evidence.listState == .retained)
    let rows = try #require(evidence.batteries)
    #expect(rows.map(\.status) == ["AC Power", "Discharging", "Charging"])
    #expect(evidence.listedRowCount == 9)
    #expect(evidence.droppedRowCount == 6)
}

@Test func f049AllDroppedListStillDegradesThermalIndependently() throws {
    let evidence = try decodeF049ListRetention(#"""
        {"batteries":[null],"thermal":"nope"}
        """#)
    #expect(evidence.listState == .allDropped)
    #expect(evidence.batteries == nil)
    #expect(evidence.power.batteryPowerWatts == nil)
    #expect(evidence.power.direction == nil)
}

@Test func f049MixedPlaceholderFieldsKeepRowAndCountDroppedElementOnce() throws {
    let evidence = try decodeF049ListRetention(#"""
        {"batteries":[
            {"percent":101,"capacity":0,"cycle_count":0},
            {"status":"Discharging"}
        ]}
        """#)
    #expect(evidence.listState == .retained)
    let rows = try #require(evidence.batteries)
    #expect(rows.map(\.status) == ["Discharging"])
    #expect(evidence.listedRowCount == 2)
    #expect(evidence.droppedRowCount == 1)
}
