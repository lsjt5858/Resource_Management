import Foundation
@testable import ResourceCore
#if !MOLE_MEMORY_CHECK
import Testing
@Test func batteryTimeLeftHasValidMinutes() throws { try checkBatteryTimeLeft() }
#endif

private enum TimeLeftFixtureFailure: Error { case mismatchedReading }
private func verifyTimeLeft(_ condition: Bool) throws {
    if !condition { throw TimeLeftFixtureFailure.mismatchedReading }
}

// F049 续作 · 续航时长分钟边界校验。内存离屏夹具：只解码状态快照 JSON，不访问
// 电池设置、不调用硬件探针、不读宿主电源信息，不触发任何前台或真实充放电操作。
//
// 既有正则只约束 `h:mm` 的位数，未约束分钟取值；`75:99`、`0:75` 这类不可能的
// 时长会被当成有效续航读数。本轮把分钟限定在 00...59，Go 正常产出的时长形态
// 不变；占位串与短语碎片仍按无读数处理。

private func f049Evidence(_ json: String) throws -> BatteryEvidence {
    try JSONDecoder().decode(BatteryEvidence.self, from: Data(json.utf8))
}

private func f049TimeLeftAcceptsValidMinutes() throws {
    let evidence = try f049Evidence(#"""
        {"batteries":[
            {"percent":80,"time_left":"4:30"},
            {"percent":70,"time_left":"12:05"},
            {"percent":60,"time_left":"0:07"},
            {"percent":50,"time_left":"9:59"}
        ]}
        """#)
    guard let rows = evidence.batteries else { throw TimeLeftFixtureFailure.mismatchedReading }
    try verifyTimeLeft(rows.map(\.timeLeft) == ["4:30", "12:05", "0:07", "9:59"])
}

private func f049TimeLeftRejectsOutOfRangeMinutes() throws {
    let evidence = try f049Evidence(#"""
        {"batteries":[
            {"percent":80,"time_left":"75:99"},
            {"percent":70,"time_left":"0:75"},
            {"percent":60,"time_left":"12:60"},
            {"percent":50,"time_left":"25:61"},
            {"percent":40,"time_left":"100:99"}
        ]}
        """#)
    guard let rows = evidence.batteries else { throw TimeLeftFixtureFailure.mismatchedReading }
    // 分钟越界的时长不上升为续航读数；行内其它字段（percent）不受影响。
    try verifyTimeLeft(rows.allSatisfy { $0.timeLeft == nil })
    try verifyTimeLeft(rows.map(\.percent) == [80, 70, 60, 50, 40])
}

private func f049TimeLeftPlaceholderTokensStillDropped() throws {
    let evidence = try f049Evidence(#"""
        {"batteries":[
            {"percent":80,"time_left":""},
            {"percent":70,"time_left":"0:00"},
            {"percent":60,"time_left":"no"},
            {"percent":50,"time_left":"estimate"}
        ]}
        """#)
    guard let rows = evidence.batteries else { throw TimeLeftFixtureFailure.mismatchedReading }
    try verifyTimeLeft(rows.map(\.timeLeft) == [nil, nil, nil, nil])
}

func checkBatteryTimeLeft() throws {
    try f049TimeLeftAcceptsValidMinutes()
    try f049TimeLeftRejectsOutOfRangeMinutes()
    try f049TimeLeftPlaceholderTokensStillDropped()
}
