import ResourceCore
import SwiftUI

/// A filter over the displayed snapshot. Editing it never asks for a new sample.
struct ProcessRankingContent: View {
    let ranking: ProcessRanking?
    @State private var query = ""

    var body: some View {
        let topRows = ranking?.rows?.prefix(5)
        VStack(alignment: .leading, spacing: 8) {
            sampleDetails
            TextField("榜内搜索：名称或精确 PID", text: $query)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 320)
                .disabled(topRows?.isEmpty != false)

            if let topRows {
                if topRows.isEmpty {
                    notice("进程榜为空")
                } else {
                    let matches = ranking?.rows(matching: query) ?? []
                    // Keep the original membership and order even if an input
                    // contains more rows than the current Go contract allows.
                    let shown = topRows.filter { matches.contains($0) }
                    if shown.isEmpty {
                        notice("没有匹配的进程")
                    } else {
                        ForEach(Array(shown.enumerated()), id: \.offset) { index, row in
                            if index > 0 { Divider().accessibilityHidden(true) }
                            RankingRow(row: row)
                        }
                    }
                }
            } else {
                notice("未取得进程榜")
            }
        }
    }

    private var sampleDetails: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let time = ranking?.collectedAt {
                Text("进程采样时间：\(time, format: .dateTime.year().month(.twoDigits).day(.twoDigits).hour().minute().second())")
                    .monospacedDigit()
            } else {
                Text("进程采样时间：未采集")
            }
            if ranking?.freshness == .stale {
                Text("上次采样（缓存已陈旧）").foregroundStyle(.orange)
            } else if ranking?.freshness == .unknown, ranking?.rows != nil {
                Text("缓存时效未标记")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func notice(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
    }
}

private struct RankingRow: View {
    let row: ProcessRanking.Row

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                name.lineLimit(1)
                pid
                Spacer(minLength: 12)
                cpu.frame(minWidth: 96, alignment: .trailing)
                memory.frame(minWidth: 130, alignment: .trailing)
            }
            VStack(alignment: .leading, spacing: 4) {
                name.lineLimit(2)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        pid
                        cpu
                        memory
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        pid
                        cpu
                        memory
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var name: some View {
        Text(row.name ?? "名称未采集")
            .font(.callout)
            .truncationMode(.middle)
            .help(row.name ?? "名称未采集")
    }

    private var pid: some View {
        Text("PID \(String(row.pid))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
    }

    private var cpu: some View {
        Text("CPU \(DashboardFormat.percent(row.cpuPercent))").font(.caption.monospacedDigit())
    }

    private var memory: some View {
        let value = row.residentMemoryBytes.map { $0 == 0 ? "0 B" : DashboardFormat.bytes($0) } ?? "未采集"
        return Text("驻留内存 \(value)").font(.caption.monospacedDigit())
    }
}
