import Foundation
import Testing
@testable import ResourceCore

// F044 · 健康分扣分明细解码契约。独立 fixtures：只解码 JSON，不访问宿主、
// 不启动 App。旧快照缺 explanation 时明细 unavailable，不补算扣分；既有
// health_score / health_score_msg 原样透传。

private func decodeSnapshot(_ json: String) throws -> HealthSnapshot {
    try JSONDecoder().decode(HealthSnapshot.self, from: Data(json.utf8))
}

private let fullExplanationJSON = """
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
"""

@Suite struct HealthExplanationTests {

    @Test func fullExplanationDecodesIntoReadyBreakdown() throws {
        let snapshot = try decodeSnapshot(fullExplanationJSON)
        let breakdown = HealthExplainer.breakdown(snapshot)

        #expect(breakdown.state == .ready)
        #expect(breakdown.score == 62)
        #expect(breakdown.message == "Fair: High CPU, Disk Almost Full")
        #expect(breakdown.factors.count == 9)

        let cpu = try #require(breakdown.factors.first { $0.kind == "cpu" })
        #expect(cpu.state == .available)
        #expect(cpu.deduction == 18.0)
        #expect(cpu.severity == "warn")
        #expect(cpu.issue == "High CPU")

        let battery = try #require(breakdown.factors.first { $0.kind == "battery" })
        #expect(battery.state == .unavailable)
        #expect(battery.severity == "unknown")
        #expect(battery.deduction == nil)

        let thermal = try #require(breakdown.factors.first { $0.kind == "thermal" })
        #expect(thermal.state == .unavailable)
        #expect(thermal.severity == "unknown")

        // 未核验/缺项因素不带扣分数值，不能渲染成“无扣分”或正常。
        for factor in breakdown.factors {
            if factor.state != .available {
                #expect(factor.deduction == nil)
                #expect(factor.severity != "ok")
            }
        }
    }

    @Test func capRecordedButNotAppliedIsPreserved() throws {
        let snapshot = try decodeSnapshot(fullExplanationJSON)
        let breakdown = HealthExplainer.breakdown(snapshot)
        let cap = try #require(breakdown.caps.first)
        #expect(cap.kind == "smart_failing")
        #expect(cap.bound == 44)
        #expect(cap.applied == false)
        #expect(cap.reason == "Disk SMART Failing")
    }

    @Test func legacySnapshotWithoutExplanationStaysUnavailable() throws {
        // 旧 schema 只有分值与文案，没有 health_explanation。
        let snapshot = try decodeSnapshot(#"{"health_score":84,"health_score_msg":"Good"}"#)
        let breakdown = HealthExplainer.breakdown(snapshot)

        #expect(breakdown.state == .unavailable)
        #expect(breakdown.score == 84)
        #expect(breakdown.message == "Good")
        #expect(breakdown.factors.isEmpty)
        #expect(breakdown.caps.isEmpty)
    }

    @Test func missingOptionalFieldsAreNotCoercedToZero() throws {
        let snapshot = try decodeSnapshot("""
        {
          "health_explanation": {
            "score": 70,
            "message": "Good",
            "factors": [
              {"kind": "cpu", "state": "available", "severity": "ok"}
            ],
            "caps": []
          }
        }
        """)
        let breakdown = HealthExplainer.breakdown(snapshot)
        let cpu = try #require(breakdown.factors.first)
        #expect(cpu.deduction == nil)
        #expect(cpu.issue == nil)
        #expect(breakdown.score == 70)
    }

    @Test func unknownStateStringFallsBackToUnknown() throws {
        let snapshot = try decodeSnapshot("""
        {
          "health_explanation": {
            "score": 100,
            "message": "Excellent",
            "factors": [
              {"kind": "disk", "state": "maybe", "deduction": 0, "severity": "ok"}
            ],
            "caps": []
          }
        }
        """)
        let breakdown = HealthExplainer.breakdown(snapshot)
        let disk = try #require(breakdown.factors.first)
        #expect(disk.state == .unknown)
    }

    @Test func explanationMissingScoreFallsBackToSnapshotScore() throws {
        let snapshot = try decodeSnapshot("""
        {
          "health_score": 77,
          "health_score_msg": "Good",
          "health_explanation": {"message": "Good", "factors": [], "caps": []}
        }
        """)
        let breakdown = HealthExplainer.breakdown(snapshot)
        #expect(breakdown.score == 77)
        #expect(breakdown.message == "Good")
    }

    @Test func factorLabelsMapKnownKeysAndKeepUnknownKey() {
        #expect(HealthLabels.factorKind("cpu") == "CPU 占用")
        #expect(HealthLabels.factorKind("memory_pressure") == "内存压力")
        #expect(HealthLabels.factorKind("disk_smart") == "磁盘 SMART")
        #expect(HealthLabels.factorKind("disk_io") == "磁盘读写")
        #expect(HealthLabels.factorKind("uptime") == "运行时长")
        #expect(HealthLabels.factorKind("future_factor") == "future_factor")

        #expect(HealthLabels.state(.available) == "实测")
        #expect(HealthLabels.state(.unavailable) == "未核验")
        #expect(HealthLabels.state(.absent) == "无此硬件")
        #expect(HealthLabels.state(.unknown) == "未知")
    }
}
