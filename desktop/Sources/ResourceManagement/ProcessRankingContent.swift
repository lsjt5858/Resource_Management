import ResourceCore
import SwiftUI

/// A filter over the displayed snapshot. Editing it never asks for a new sample.
struct ProcessRankingContent: View {
    let ranking: ProcessRanking?
    var preview = false
    @State private var query = ""
    @State private var selection: ProcessOriginF052.Selection?
    @FocusState private var searchFocused: Bool

    var body: some View {
        let topRows = ranking?.rows?.prefix(ProcessRanking.displayLimit)
        let shown = ranking?.displayedIndices(matching: query) ?? []
        let activeIndex = selection?.visibleIndex(in: ranking, among: shown)
        VStack(alignment: .leading, spacing: 8) {
            sampleDetails
            TextField("榜内搜索：名称或精确 PID", text: $query)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 320)
                .disabled(topRows?.isEmpty != false)
                .focused($searchFocused)
                .focusedSceneValue(\.dashboardFind, preview || topRows?.isEmpty != false ? nil : focusSearch)
                .accessibilityIdentifier("status.processSearch")

            if let ranking, let topRows {
                if topRows.isEmpty {
                    notice("进程榜为空")
                } else if shown.isEmpty {
                    notice("没有匹配的进程")
                } else {
                    ForEach(shown, id: \.self) { index in
                        if index != shown.first { Divider().accessibilityHidden(true) }
                        let isOpen = activeIndex == index
                        Button {
                            selection = isOpen ? nil : ProcessOriginF052.Selection(ranking: ranking, rowIndex: index)
                        } label: {
                            HStack(spacing: 8) {
                                RankingRow(row: topRows[index])
                                Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(isOpen ? "收起进程来源" : "查看进程来源")
                        .accessibilityIdentifier("status.processOrigin.row.\(index)")
                        if isOpen, let origin = ProcessOriginF052(ranking: ranking, rowIndex: index) {
                            ProcessOriginContentF052(origin: origin)
                        }
                    }
                }
            } else {
                notice("未取得进程榜")
            }
        }
        .onChange(of: activeIndex) { _, index in
            if index == nil { selection = nil }
        }
    }

    private func focusSearch() {
        guard ranking?.rows?.isEmpty == false else { return }
        searchFocused = true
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
