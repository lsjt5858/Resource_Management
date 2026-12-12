import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

// F044 · 健康扣分明细视图契约。离屏构建视图，不激活应用、不读取宿主指标。
// 原值/文案透传；上限未生效也要成行；快快照/旧快照缺解释时走不可用分支。

private func decode(_ json: String) throws -> HealthBreakdown {
    let snapshot = try JSONDecoder().decode(HealthSnapshot.self, from: Data(json.utf8))
    return HealthExplainer.breakdown(snapshot)
}

private let readyJSON = """
{
  "health_score": 44,
  "health_score_msg": "Fair: Disk SMART Failing",
  "health_explanation": {
    "score": 44,
    "message": "Fair: Disk SMART Failing",
    "factors": [
      {"kind": "cpu", "state": "available", "deduction": 0, "severity": "ok"},
      {"kind": "disk_smart", "state": "available", "deduction": 0, "severity": "danger", "issue": "Disk SMART Failing"}
    ],
    "caps": [
      {"kind": "smart_failing", "bound": 44, "applied": true, "reason": "Disk SMART Failing"}
    ]
  }
}
"""

@Suite struct HealthBreakdownViewF044Tests {

    @MainActor
    @Test func readyViewBuildsWithFactorsAndAppliedCap() throws {
        let breakdown = try decode(readyJSON)
        let view = HealthBreakdownView(breakdown: breakdown)
        #expect(breakdown.state == .ready)
        #expect(breakdown.factors.count == 2)
        #expect(breakdown.caps.first?.applied == true)
        _ = view
    }

    @MainActor
    @Test func legacySnapshotViewStaysUnavailableWithEmptyRows() throws {
        let breakdown = try decode(#"{"health_score":91,"health_score_msg":"Excellent"}"#)
        let view = HealthBreakdownView(breakdown: breakdown)
        #expect(breakdown.state == .unavailable)
        #expect(breakdown.factors.isEmpty)
        #expect(breakdown.caps.isEmpty)
        #expect(breakdown.score == 91)
        #expect(breakdown.message == "Excellent")
        _ = view
    }

    @MainActor
    @Test func capNotAppliedStillRendersAsRecord() throws {
        let breakdown = try decode("""
        {
          "health_explanation": {
            "score": 20,
            "message": "Needs Attention",
            "factors": [],
            "caps": [
              {"kind": "smart_failing", "bound": 44, "applied": false, "reason": "Disk SMART Failing"}
            ]
          }
        }
        """)
        let cap = try #require(breakdown.caps.first)
        #expect(cap.applied == false)
        #expect(cap.bound == 44)
        let view = HealthBreakdownView(breakdown: breakdown)
        _ = view
    }

    @MainActor
    @Test func deductionTextHidesNoDeductionForUnknownSeverity() throws {
        let unknown = HealthFactorRow(kind: "battery", state: .available, deduction: nil, severity: "unknown", issue: nil)
        #expect(HealthBreakdownView.deductionText(unknown) == "—")

        let ok = HealthFactorRow(kind: "memory", state: .available, deduction: 0, severity: "ok", issue: nil)
        #expect(HealthBreakdownView.deductionText(ok) == "无扣分")

        let danger = HealthFactorRow(kind: "cpu", state: .available, deduction: 18, severity: "danger", issue: "High CPU")
        #expect(HealthBreakdownView.deductionText(danger) == "-18")

        let unverified = HealthFactorRow(kind: "battery", state: .unavailable, deduction: nil, severity: "unknown", issue: nil)
        #expect(HealthBreakdownView.deductionText(unverified) == "—")
    }

    @MainActor
    @Test func fastSnapshotUnavailableFactorsAreNotTreatedAsCollected() throws {
        let breakdown = try decode("""
        {
          "health_explanation": {
            "score": 100,
            "message": "Excellent",
            "factors": [
              {"kind": "battery", "state": "unavailable", "severity": "unknown"},
              {"kind": "thermal", "state": "unavailable", "severity": "unknown"},
              {"kind": "uptime", "state": "unavailable", "severity": "unknown"}
            ],
            "caps": []
          }
        }
        """)
        let battery = try #require(breakdown.factors.first { $0.kind == "battery" })
        #expect(battery.state == .unavailable)
        let thermal = try #require(breakdown.factors.first { $0.kind == "thermal" })
        #expect(thermal.state == .unavailable)
        let uptime = try #require(breakdown.factors.first { $0.kind == "uptime" })
        #expect(uptime.state == .unavailable)
        // 未核验/无硬件因素都不得标成 ok，也不带零扣分。
        for factor in breakdown.factors {
            #expect(factor.severity != "ok")
            if factor.state != .available {
                #expect(factor.deduction == nil)
            }
        }
        let view = HealthBreakdownView(breakdown: breakdown)
        _ = view
    }
}
