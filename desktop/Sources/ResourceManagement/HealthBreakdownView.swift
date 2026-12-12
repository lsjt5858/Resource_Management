import ResourceCore
import SwiftUI

// F044 · 独立健康扣分明细视图。
//
// 挂点由状态页统一接入；本组件不读取宿主指标、不重算阈值，只渲染
// `HealthBreakdown`：既有分值与文案原样透传，逐因素扣分、硬上限与可用性
// 分行呈现。解释缺失时只说明明细未随快照返回，不补推断。

struct HealthBreakdownView: View {
    let breakdown: HealthBreakdown

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            switch breakdown.state {
            case .unavailable:
                Text("扣分明细未随快照返回；仅显示 CLI 既有健康分与文案。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .ready:
                factorList
                capList
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("健康分扣分明细").font(.subheadline.weight(.medium))
                Spacer()
                if let score = breakdown.score {
                    Text("\(score)").font(.title2.monospacedDigit())
                }
            }
            if let message = breakdown.message, !message.isEmpty {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var factorList: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(breakdown.factors) { row in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(HealthLabels.factorKind(row.kind))
                        .font(.callout)
                    Text(HealthLabels.state(row.state))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(Self.deductionText(row))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(severityColor(row.severity))
                }
                if let issue = row.issue, !issue.isEmpty {
                    Text(issue).font(.caption).foregroundStyle(severityColor(row.severity))
                }
            }
        }
    }

    private var capList: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(breakdown.caps) { cap in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(capTitle(cap.kind)).font(.caption)
                    Text("阈值 \(cap.bound)")
                        .font(.caption.monospacedDigit())
                    Text(cap.applied ? "已生效" : "未生效")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let reason = cap.reason, !reason.isEmpty {
                        Text(reason).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    internal static func deductionText(_ row: HealthFactorRow) -> String {
        // 未核验/缺项/不可定级因素不展示“无扣分”；只有已采集且可定级因素才给扣分数值或 0。
        guard row.state == .available, row.severity != "unknown" else { return "—" }
        guard let deduction = row.deduction, deduction > 0 else { return "无扣分" }
        let value = deduction.formatted(.number.precision(.fractionLength(0...1)))
        return "-\(value)"
    }

    private func severityColor(_ severity: String) -> Color {
        switch severity {
        case "danger": return .red
        case "warn": return .orange
        case "ok": return .green
        default: return .secondary
        }
    }

    private func capTitle(_ kind: String) -> String {
        switch kind {
        case "smart_failing": return "SMART 故障封顶"
        case "floor": return "下限钳制"
        case "ceiling": return "上限钳制"
        default: return kind
        }
    }
}
