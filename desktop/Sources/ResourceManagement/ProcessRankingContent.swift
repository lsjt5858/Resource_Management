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
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 5) {
                sampleDetails
                searchField(enabled: topRows?.isEmpty == false)
            }

            if let ranking, let topRows {
                if topRows.isEmpty {
                    notice("进程榜为空")
                } else if shown.isEmpty {
                    notice("没有匹配的进程")
                    Button("清空搜索", action: clearSearch)
                } else {
                    ViewThatFits(in: .horizontal) {
                        ProcessRankingColumns {
                            Text("名称").frame(maxWidth: .infinity, alignment: .leading)
                        } memory: { Text("内存") } cpu: { Text("% CPU") } energy: { Text("能耗") } pid: { Text("PID") }
                        .fixedSize(horizontal: false, vertical: true)
                        Text("名称 · CPU · 驻留内存 · PID").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.leading, 9).padding(.trailing, 30).padding(.vertical, 6)
                    .background(DashboardTheme.surface, in: RoundedRectangle(cornerRadius: 6))
                    ForEach(shown, id: \.self) { index in
                        if index != shown.first { Divider().accessibilityHidden(true) }
                        let isOpen = activeIndex == index
                        Button {
                            selection = isOpen ? nil : ProcessOriginF052.Selection(ranking: ranking, rowIndex: index)
                        } label: {
                            HStack(spacing: 8) {
                                RankingRow(row: topRows[index])
                                Image(systemName: isOpen ? "chevron.down" : "ellipsis")
                                    .font(.caption)
                                    .frame(width: 13)
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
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

    private func searchField(enabled: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("榜内搜索：名称或精确 PID", text: $query)
                .textFieldStyle(.plain)
                .disabled(!enabled)
                .focused($searchFocused)
                .focusedSceneValue(\.dashboardFind, preview || !enabled ? nil : focusSearch)
                .accessibilityIdentifier("status.processSearch")
                .onKeyPress(.escape) {
                    guard searchFocused else { return .ignored }
                    query = ""
                    searchFocused = false
                    return .handled
                }
            if enabled && !query.isEmpty {
                Button(action: clearSearch) { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空进程搜索")
            }
        }
        .font(.caption)
        .padding(.horizontal, 8)
        .frame(maxWidth: 240, minHeight: 25)
        .background(DashboardTheme.surface, in: RoundedRectangle(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(DashboardTheme.line).allowsHitTesting(false) }
    }

    private func clearSearch() {
        query = ""
        focusSearch()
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

private struct ProcessRankingColumns<Name: View, Memory: View, CPU: View, Energy: View, PID: View>: View {
    @ViewBuilder let name: Name
    @ViewBuilder let memory: Memory
    @ViewBuilder let cpu: CPU
    @ViewBuilder let energy: Energy
    @ViewBuilder let pid: PID

    var body: some View {
        HStack(spacing: 12) {
            name.frame(minWidth: 100, maxWidth: .infinity, alignment: .leading)
            memory.frame(width: 126, alignment: .trailing)
            cpu.frame(width: 148, alignment: .trailing)
            energy.frame(width: 54, alignment: .trailing)
            pid.frame(width: 70, alignment: .trailing)
        }
    }
}

private struct RankingRow: View {
    let row: ProcessRanking.Row

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ProcessRankingColumns {
                HStack(spacing: 7) {
                    Image(systemName: "app.dashed").foregroundStyle(DashboardTheme.amber).accessibilityHidden(true)
                    name.lineLimit(1)
                }
            } memory: {
                memory
            } cpu: {
                HStack(spacing: 8) {
                    if let usage = row.cpuPercent {
                        ZStack(alignment: .leading) {
                            Capsule().fill(DashboardTheme.line)
                            Capsule().fill(usage >= 50 ? DashboardTheme.amber : Color.white.opacity(0.48))
                                .frame(width: 39 * min(usage, 100) / 100)
                        }
                        .frame(width: 39, height: 5)
                        .accessibilityHidden(true)
                    }
                    cpu
                }
            } energy: {
                Text("—").font(.caption).foregroundStyle(.secondary)
                    .accessibilityLabel("能耗未采集")
            } pid: { pid }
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
