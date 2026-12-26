import ResourceCore
import SwiftUI

/// A filter over the displayed snapshot. Editing it never asks for a new sample.
struct ProcessRankingContent: View {
    let ranking: ProcessRanking?
    var preview = false
    var compactTable = false
    /// Injectable App filter for offscreen tests. Production resolves
    /// `NSRunningApplication` bundle identity; preview fixtures use app samples.
    var appProcessFilter: ((Int) -> Bool)? = nil
    @State private var compactSearchOpen = false
    @State private var order: ColumnOrder = .collector
    @State private var ascending = true
    @State private var query = ""
    @State private var selection: ProcessOriginF052.Selection?
    @StateObject private var iconStore = ProcessAppIconStore()
    @FocusState private var searchFocused: Bool

    private func isIncluded(pid: Int) -> Bool {
        if let appProcessFilter { return appProcessFilter(pid) }
        if preview { return true }
        return iconStore.isApplication(pid: pid)
    }

    var body: some View {
        let rows = ranking?.rows
        let included = Set((rows ?? []).indices.filter { isIncluded(pid: rows![$0].pid) })
        let matches = (ranking?.displayedIndices(matching: query) ?? []).filter { included.contains($0) }
        let shown = compactTable ? Self.sorted(matches, in: rows, by: order, ascending: ascending) : matches
        let activeIndex = selection?.visibleIndex(in: ranking, among: shown)
        let includedCount = included.count
        let noApplications = rows?.isEmpty == false && includedCount == 0
        Group {
            if compactTable {
                compactContent(rows: rows, includedCount: includedCount, noApplications: noApplications,
                               shown: shown, activeIndex: activeIndex)
            } else {
                legacyContent(rows: rows, includedCount: includedCount, noApplications: noApplications,
                              shown: shown, activeIndex: activeIndex)
            }
        }
        .onAppear {
            iconStore.retain(pids: ranking?.rows?.map(\.pid) ?? [])
        }
        .onChange(of: ranking?.rows) { _, rows in
            iconStore.retain(pids: rows?.map(\.pid) ?? [])
        }
        .onChange(of: activeIndex) { _, index in
            if index == nil { selection = nil }
        }
    }

    private func legacyContent(rows: [ProcessRanking.Row]?, includedCount: Int, noApplications: Bool,
                               shown: [Int], activeIndex: Int?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 5) {
                sampleDetails
                searchField(enabled: includedCount > 0)
            }

            if let ranking, let rows {
                if rows.isEmpty {
                    notice("进程榜为空")
                } else if noApplications {
                    notice("未发现带应用图标的进程")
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
                                RankingRow(row: rows[index], preview: preview, iconStore: iconStore)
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
    }

    enum ColumnOrder { case collector, name, memory, cpu, pid }

    static func sorted(_ indices: [Int], in rows: [ProcessRanking.Row]?, by order: ColumnOrder, ascending: Bool) -> [Int] {
        guard let rows, order != .collector else { return indices }
        func compare<T: Comparable>(_ a: T?, _ b: T?, _ i: Int, _ j: Int) -> Bool {
            switch (a, b) {
            case (nil, nil): return i < j
            case (nil, _): return false
            case (_, nil): return true
            case let (a?, b?): return a == b ? i < j : (ascending ? a < b : a > b)
            }
        }
        return indices.sorted { i, j in
            let a = rows[i], b = rows[j]
            switch order {
            case .collector: return i < j
            case .name: return compare(a.name?.localizedLowercase, b.name?.localizedLowercase, i, j)
            case .memory: return compare(a.residentMemoryBytes, b.residentMemoryBytes, i, j)
            case .cpu: return compare(a.cpuPercent, b.cpuPercent, i, j)
            case .pid: return compare(a.pid, b.pid, i, j)
            }
        }
    }

    private func sortHeader(_ title: String, _ column: ColumnOrder) -> some View {
        Button {
            if order == column { ascending.toggle() }
            else { order = column; ascending = column == .name || column == .pid }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                if order == column {
                    Image(systemName: ascending ? "arrow.up" : "arrow.down").accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(order == column ? Color.primary : Color.secondary)
        .accessibilityValue(order == column ? (ascending ? "升序" : "降序") : "未排序")
    }

    private func compactContent(rows: [ProcessRanking.Row]?, includedCount: Int, noApplications: Bool,
                                shown: [Int], activeIndex: Int?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                ProcessRankingColumns(compact: true) {
                    HStack(spacing: 4) {
                        sortHeader(rows.map { _ in "名称（\(includedCount)）" } ?? "名称", .name)
                        if order != .collector {
                            Button {
                                order = .collector
                                ascending = true
                            } label: {
                                Image(systemName: "arrow.counterclockwise").font(.system(size: 9))
                            }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                            .help("恢复采集顺序").accessibilityLabel("恢复采集顺序")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } memory: { sortHeader("内存", .memory) } cpu: { sortHeader("% CPU", .cpu) }
                  energy: { Text("能耗").foregroundStyle(.secondary).help("当前采样不提供进程能耗") }
                  pid: { sortHeader("PID", .pid) }
                Button {
                    if compactSearchOpen { query = ""; searchFocused = false; compactSearchOpen = false }
                    else { focusSearch() }
                } label: {
                    Image(systemName: compactSearchOpen ? "xmark.circle" : "magnifyingglass").frame(width: 16)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .disabled(includedCount == 0)
                .accessibilityLabel(compactSearchOpen ? "关闭进程搜索" : "搜索进程")
            }
            .font(.system(size: 11, weight: .semibold))
            .padding(.leading, 22).padding(.trailing, 16).frame(height: 24)
            .focusedSceneValue(\.dashboardFind, preview || includedCount == 0 ? nil : focusSearch)
            Divider().opacity(0.3)
            if compactSearchOpen {
                searchField(enabled: includedCount > 0).padding(8)
                    .onAppear { if compactSearchOpen { searchFocused = true } }
            }
            if let ranking, let rows, !shown.isEmpty {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(shown, id: \.self) { index in
                        let row = rows[index]
                        let isOpen = activeIndex == index
                        HStack(spacing: 7) {
                            RankingRow(row: row, compact: true, preview: preview, iconStore: iconStore)
                            Button {
                                selection = isOpen ? nil : ProcessOriginF052.Selection(ranking: ranking, rowIndex: index)
                            } label: {
                                Image(systemName: isOpen ? "chevron.down" : "ellipsis").frame(width: 16, height: 30)
                            }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                            .accessibilityLabel(isOpen ? "收起进程来源" : "查看进程来源")
                            .accessibilityIdentifier("status.processOrigin.row.\(index)")
                        }.padding(.leading, 12).padding(.trailing, 16)
                        if isOpen, let origin = ProcessOriginF052(ranking: ranking, rowIndex: index) {
                            ProcessOriginContentF052(origin: origin).padding(.horizontal, 16)
                        }
                    }
                }
            } else {
                notice(rows == nil ? "未取得进程榜" : rows?.isEmpty == true ? "进程榜为空" : noApplications ? "未发现带应用图标的进程" : "没有匹配的进程")
                    .padding(12)
            }
            sampleDetails.padding(.horizontal, 16).padding(.vertical, 6)
        }
        .background(DashboardTheme.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(DashboardTheme.line).allowsHitTesting(false) }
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
                    if compactTable { compactSearchOpen = false }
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
        if compactTable {
            compactSearchOpen = true
        }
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
    var compact = false
    @ViewBuilder let name: Name
    @ViewBuilder let memory: Memory
    @ViewBuilder let cpu: CPU
    @ViewBuilder let energy: Energy
    @ViewBuilder let pid: PID

    var body: some View {
        if compact {
            GeometryReader { geometry in
                let width = geometry.size.width
                HStack(spacing: 0) {
                    name.frame(width: width * 0.50, alignment: .leading)
                    memory.frame(width: width * 0.12, alignment: .trailing)
                    cpu.frame(width: width * 0.15, alignment: .trailing)
                    energy.frame(width: width * 0.10, alignment: .trailing)
                    pid.frame(width: width * 0.13, alignment: .trailing)
                }.frame(height: geometry.size.height)
            }
        } else {
            HStack(spacing: 12) {
                name.frame(minWidth: 100, maxWidth: .infinity, alignment: .leading)
                memory.frame(width: 126, alignment: .trailing)
                cpu.frame(width: 148, alignment: .trailing)
                energy.frame(width: 54, alignment: .trailing)
                pid.frame(width: 70, alignment: .trailing)
            }
        }
    }
}

private struct RankingRow: View {
    let row: ProcessRanking.Row
    var compact = false
    var preview = false
    let iconStore: ProcessAppIconStore

    var body: some View {
        if compact {
            ProcessRankingColumns(compact: true) {
                HStack(spacing: 6) {
                    Rectangle().fill(row.cpuPercent.map { $0 >= 40 ? loadColor($0) : DashboardTheme.line } ?? DashboardTheme.line)
                        .frame(width: 3, height: 14).accessibilityHidden(true)
                    ProcessAppIcon(pid: row.pid, preview: preview, store: iconStore, size: 16)
                    name.fontWeight(.semibold).lineLimit(1)
                }
            } memory: {
                Text(row.residentMemoryBytes.map(DashboardFormat.bytes) ?? "—").foregroundStyle(.secondary)
                    .accessibilityLabel(row.residentMemoryBytes.map { "驻留内存 \(DashboardFormat.bytes($0))" } ?? "驻留内存未采集")
            } cpu: {
                HStack(spacing: 12) {
                    if let usage = row.cpuPercent {
                        Capsule().fill(DashboardTheme.line)
                            .overlay(alignment: .leading) {
                                Capsule().fill(loadColor(usage)).frame(width: min(100, usage) / 100 * 48)
                            }
                            .frame(width: 48, height: 6).accessibilityHidden(true)
                        Text(usage.formatted(.number.precision(.fractionLength(1))))
                            .foregroundStyle(usage >= 40 ? loadColor(usage) : .secondary)
                            .accessibilityLabel("CPU \(DashboardFormat.percent(usage))")
                            .frame(width: 36, alignment: .trailing)
                    } else { Text("—").foregroundStyle(.secondary).accessibilityLabel("CPU 未采集") }
                }
            } energy: {
                Text("—").foregroundStyle(.secondary).accessibilityLabel("能耗未采集")
            } pid: {
                Text(String(row.pid)).foregroundStyle(.secondary).accessibilityLabel("PID \(row.pid)")
            }
            .font(.system(size: 12)).monospacedDigit().frame(minHeight: 30)
            .accessibilityElement(children: .combine)
        } else { legacyBody }
    }

    private func loadColor(_ usage: Double) -> Color {
        usage >= 100 ? Color(red: 0.96, green: 0.47, blue: 0.44) : usage >= 40 ? DashboardTheme.amber : .white.opacity(0.5)
    }

    private var legacyBody: some View {
        ViewThatFits(in: .horizontal) {
            ProcessRankingColumns {
                HStack(spacing: 7) {
                    ProcessAppIcon(pid: row.pid, preview: preview, store: iconStore, size: 16)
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
