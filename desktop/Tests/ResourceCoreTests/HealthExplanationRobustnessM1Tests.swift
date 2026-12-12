import Foundation
@testable import ResourceCore

// M1 只读证据审查 · F044 健康扣分明细健壮性隔离夹具。
// 纯内存解码合成 JSON：不启动 CLI、不访问宿主指标、不激活应用、不触发评分重算。
// 守卫只作用于坏字段 / 越界上限 / 重复键 / 脏文案；生产者合法快照口径不变。

private func decodeBreakdown(_ json: String) throws -> HealthBreakdown {
    let snapshot = try JSONDecoder().decode(HealthSnapshot.self, from: Data(json.utf8))
    return HealthExplainer.breakdown(snapshot)
}

private enum M1HealthCheckError: Error { case mismatch(String) }

private func verify(_ condition: Bool, _ label: String) throws {
    guard condition else { throw M1HealthCheckError.mismatch(label) }
}

private func firstFactor(_ breakdown: HealthBreakdown, _ kind: String) -> HealthFactorRow? {
    breakdown.factors.first { $0.kind == kind }
}

// C01 · 有限且非负的扣分原样保留；负值置 nil，同行其它字段不动。
// JSONDecoder 本身不接受 NaN / Infinity 字面量；非有限守卫保留给直接构造模型的调用方。
private func checkValidDeductionPreserved() throws {
    let breakdown = try decodeBreakdown("""
    {
      "health_explanation": {
        "score": 70,
        "message": "Good",
        "factors": [
          {"kind": "cpu", "state": "available", "deduction": 18.0, "severity": "warn", "issue": "High CPU"},
          {"kind": "memory", "state": "available", "deduction": 0, "severity": "ok"},
          {"kind": "battery", "state": "unavailable", "severity": "unknown"}
        ],
        "caps": []
      }
    }
    """)
    let cpu = try verifyFactor(firstFactor(breakdown, "cpu"), "cpu")
    try verify(cpu.deduction == 18.0, "positive deduction preserved")
    let memory = try verifyFactor(firstFactor(breakdown, "memory"), "memory")
    try verify(memory.deduction == 0, "zero deduction preserved")
    let battery = try verifyFactor(firstFactor(breakdown, "battery"), "battery")
    try verify(battery.deduction == nil, "nil deduction preserved")
}

private func checkInvalidDeductionDropsToNil() throws {
    let breakdown = try decodeBreakdown("""
    {
      "health_explanation": {
        "score": 70,
        "message": "Good",
        "factors": [
          {"kind": "cpu", "state": "available", "deduction": -3, "severity": "warn", "issue": "High CPU"},
          {"kind": "memory", "state": "available", "deduction": -0.5, "severity": "warn"},
          {"kind": "disk", "state": "available", "deduction": -2.5, "severity": "danger", "issue": "Disk Almost Full"}
        ],
        "caps": []
      }
    }
    """)
    try verify(breakdown.factors.count == 3, "invalid deduction does not drop its row")
    for factor in breakdown.factors {
        try verify(factor.deduction == nil, "invalid deduction -> nil: \(factor.kind)")
    }
    let cpu = try verifyFactor(firstFactor(breakdown, "cpu"), "cpu")
    try verify(cpu.severity == "warn" && cpu.issue == "High CPU", "sibling fields kept")
    let disk = try verifyFactor(firstFactor(breakdown, "disk"), "disk")
    try verify(disk.issue == "Disk Almost Full", "issue kept when deduction invalid")
}

// C02 · 同一因素键重复出现时保留首条，后续重复键丢弃。
private func checkDuplicateFactorKindKeepsFirst() throws {
    let breakdown = try decodeBreakdown("""
    {
      "health_explanation": {
        "score": 62,
        "message": "Fair",
        "factors": [
          {"kind": "cpu", "state": "available", "deduction": 18.0, "severity": "warn", "issue": "First"},
          {"kind": "cpu", "state": "unavailable", "deduction": null, "severity": "unknown", "issue": "Duplicate"},
          {"kind": "memory", "state": "available", "deduction": 0, "severity": "ok"}
        ],
        "caps": []
      }
    }
    """)
    let cpuRows = breakdown.factors.filter { $0.kind == "cpu" }
    try verify(cpuRows.count == 1, "duplicate kind kept once")
    try verify(cpuRows.first?.deduction == 18.0 && cpuRows.first?.issue == "First", "first occurrence kept")
    try verify(breakdown.factors.count == 2, "order of first occurrences preserved")
}

// C03 · 上限 bound 只采信 0...100；越界上限行丢弃，合法 0 / 44 / 100 保留。
private func checkOutOfRangeCapBoundDropped() throws {
    let breakdown = try decodeBreakdown("""
    {
      "health_explanation": {
        "score": 44,
        "message": "Fair: Disk SMART Failing",
        "factors": [],
        "caps": [
          {"kind": "smart_failing", "bound": 44, "applied": false, "reason": "Disk SMART Failing"},
          {"kind": "floor", "bound": 0, "applied": true},
          {"kind": "ceiling", "bound": 100, "applied": true},
          {"kind": "smart_failing", "bound": -5, "applied": true},
          {"kind": "ceiling", "bound": 9999, "applied": false}
        ]
      }
    }
    """)
    try verify(breakdown.caps.map(\.bound) == [44, 0, 100], "out-of-range bounds dropped")
    let smart = breakdown.caps.first { $0.bound == 44 }
    try verify(smart?.applied == false && smart?.reason == "Disk SMART Failing", "cap siblings kept")
}

// C04 · 问题文案裁剪首尾空白；控制字符 / 换行片段与空串置 nil。
private func checkIssueTextCleaned() throws {
    let breakdown = try decodeBreakdown("""
    {
      "health_explanation": {
        "score": 70,
        "message": "Good",
        "factors": [
          {"kind": "cpu", "state": "available", "deduction": 3, "severity": "warn", "issue": "  High CPU  "},
          {"kind": "memory", "state": "available", "deduction": 0, "severity": "ok", "issue": "   "},
          {"kind": "disk", "state": "available", "deduction": 2, "severity": "warn", "issue": "Disk\\nAlmost Full"},
          {"kind": "thermal", "state": "available", "deduction": 1, "severity": "warn", "issue": "Overheating\\tNow"}
        ],
        "caps": []
      }
    }
    """)
    let cpu = try verifyFactor(firstFactor(breakdown, "cpu"), "cpu")
    try verify(cpu.issue == "High CPU", "whitespace trimmed")
    let memory = try verifyFactor(firstFactor(breakdown, "memory"), "memory")
    try verify(memory.issue == nil, "blank issue -> nil")
    let disk = try verifyFactor(firstFactor(breakdown, "disk"), "disk")
    try verify(disk.issue == nil, "newline issue -> nil")
    let thermal = try verifyFactor(firstFactor(breakdown, "thermal"), "thermal")
    try verify(thermal.issue == nil, "control-char issue -> nil")
}

// 回归 · 生产者形态的全量 fixture 结果不变：9 因素 + 1 上限，数值与文案原样透传。
private func checkProducerShapeFixtureUnchanged() throws {
    let breakdown = try decodeBreakdown("""
    {
      "health_score": 62,
      "health_score_msg": "Fair: High CPU, Disk Almost Full",
      "health_explanation": {
        "score": 62,
        "message": "Fair: High CPU, Disk Almost Full",
        "factors": [
          {"kind": "cpu", "state": "available", "deduction": 18.0, "severity": "warn", "issue": "High CPU"},
          {"kind": "memory", "state": "available", "deduction": 0, "severity": "ok"},
          {"kind": "memory_pressure", "state": "unavailable", "severity": "unknown"},
          {"kind": "disk", "state": "available", "deduction": 12.0, "severity": "danger", "issue": "Disk Almost Full"},
          {"kind": "disk_smart", "state": "available", "deduction": 0, "severity": "ok"},
          {"kind": "thermal", "state": "unavailable", "severity": "unknown"},
          {"kind": "disk_io", "state": "available", "deduction": 0, "severity": "ok"},
          {"kind": "battery", "state": "unavailable", "severity": "unknown"},
          {"kind": "uptime", "state": "unavailable", "severity": "unknown"}
        ],
        "caps": [
          {"kind": "smart_failing", "bound": 44, "applied": false, "reason": "Disk SMART Failing"}
        ]
      }
    }
    """)
    try verify(breakdown.state == .ready, "ready state kept")
    try verify(breakdown.factors.count == 9, "producer factor count unchanged")
    try verify(breakdown.caps.count == 1, "producer cap count unchanged")
    let cpu = try verifyFactor(firstFactor(breakdown, "cpu"), "cpu")
    try verify(cpu.deduction == 18.0 && cpu.issue == "High CPU", "producer deduction/issue kept")
}

private func verifyFactor(_ row: HealthFactorRow?, _ kind: String) throws -> HealthFactorRow {
    guard let row else { throw M1HealthCheckError.mismatch("missing factor \(kind)") }
    return row
}

func checkHealthExplanationRobustnessM1() throws {
    try checkValidDeductionPreserved()
    try checkInvalidDeductionDropsToNil()
    try checkDuplicateFactorKindKeepsFirst()
    try checkOutOfRangeCapBoundDropped()
    try checkIssueTextCleaned()
    try checkProducerShapeFixtureUnchanged()
}

#if !MOLE_MEMORY_CHECK
import Testing

@Suite struct HealthExplanationRobustnessM1Tests {
    @Test func validDeductionPreserved() throws { try checkValidDeductionPreserved() }
    @Test func invalidDeductionDropsToNil() throws { try checkInvalidDeductionDropsToNil() }
    @Test func duplicateFactorKindKeepsFirst() throws { try checkDuplicateFactorKindKeepsFirst() }
    @Test func outOfRangeCapBoundDropped() throws { try checkOutOfRangeCapBoundDropped() }
    @Test func issueTextCleaned() throws { try checkIssueTextCleaned() }
    @Test func producerShapeFixtureUnchanged() throws { try checkProducerShapeFixtureUnchanged() }
}
#endif
