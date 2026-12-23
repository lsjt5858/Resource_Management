import ResourceCore
import SwiftUI

/// The eight overview cards share a row height. All dashboard values come from
/// the existing read-only snapshot; unavailable telemetry stays unavailable.
struct StatusDashboardPage: View {
    let preview: Bool
    let busy: Bool
    let snapshot: Snapshot?
    let onRefresh: () -> Void
    let onStop: () -> Void

    @State private var showHealthExplanation = false
    @State private var trends = StatusTrendStore()
    var previewHealthExpanded = false
    var onDiagnostics: (() -> Void)? = nil
    var interruption: Dashboard.ReadInterruption? = nil
    var readError: String? = nil
    /// 状态页可见且非预览时每 5 秒补充一次真实快照，驱动卡片趋势图更新。
    var autoRefresh: Bool = false

    var body: some View {
        GeometryReader { geometry in
            // Normal windows keep the cards fixed and scroll the lower section;
            // very short windows fall back to one page scroll so nothing clips.
            scrollContent(wide: geometry.size.width >= 900, pinnedCards: geometry.size.height >= 600)
        }
        .task(id: snapshot?.collected_at) {
            if preview {
                if trends.memory.isEmpty { trends = .preview(snapshot) }
            } else {
                var next = trends
                next.record(snapshot)
                if next != trends { trends = next }
            }
        }
        .task(id: busy) {
            guard autoRefresh, !preview, !busy else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                if Task.isCancelled { return }
                onRefresh()
            }
        }
    }

    @ViewBuilder
    private var interruptionView: some View {
        if let interruption, !busy {
            let detail = interruption == .failed ? "状态刷新失败" : "状态读取已取消"
            Label(snapshot == nil ? detail + "，尚无快照。" : detail + "，下方为上次成功的快照。",
                  systemImage: interruption == .failed ? "exclamationmark.triangle" : "stop.circle")
                .font(.callout)
                .foregroundStyle(interruption == .failed ? Color.orange : Color.secondary)
                .accessibilityIdentifier("status.readFeedback")
            if let readError { Text(readError).font(.caption).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder
    private func scrollContent(wide: Bool, pinnedCards: Bool) -> some View {
        let hardwareInfo = StatusCardInfoBuilder.hardware(snapshot)
        let cpuInfo = StatusCardInfoBuilder.cpu(snapshot)
        let gpuInfo = StatusCardInfoBuilder.gpu(snapshot)
        let memoryInfo = StatusCardInfoBuilder.memory(snapshot)
        let batteryInfo = StatusCardInfoBuilder.battery(snapshot)
        let diskInfo = StatusCardInfoBuilder.disk(snapshot)
        let networkInfo = StatusCardInfoBuilder.network(snapshot) {
            NetworkInterfaceDisplay.localizedType(forBSDName: $0, preview: preview)
        }
        let cards = StatusCardGrid {
            healthCard(info: hardwareInfo)
            cpuCard(info: cpuInfo)
            GPUEvidenceCard(gpus: snapshot?.gpu, info: gpuInfo, trend: trends.gpu)
            memoryCard(info: memoryInfo)
            batteryCard(info: batteryInfo)
            diskCard(info: diskInfo)
            networkCard(info: networkInfo)
            FanStatusCard(preview: preview)
        }
        let bottomSections = VStack(alignment: .leading, spacing: 11) {
            if wide {
                ProcessRankingContent(ranking: snapshot?.processRanking, preview: preview, compactTable: true)
            } else {
                processCard
            }
            ProcessStopView(ranking: snapshot?.processRanking, preview: preview)
            if let breakdown = snapshot?.healthBreakdown {
                DisclosureGroup(isExpanded: preview && previewHealthExpanded ? .constant(true) : $showHealthExplanation) {
                    HealthBreakdownView(breakdown: breakdown)
                        .padding(.top, 8)
                } label: {
                    Text("查看健康评分依据").font(.callout)
                }
            }
            StatusCard(title: "蓝牙配件电量", trailing: nil) {
                BluetoothAccessoryContent(accessories: snapshot?.bluetooth)
            }
        }
        if pinnedCards {
            VStack(alignment: .leading, spacing: 11) {
                header
                interruptionView
                StatusAlertsF070View(alerts: SnapshotAlertsF070(snapshot: snapshot), preview: preview)
                cards
                ScrollView {
                    bottomSections.padding(.bottom, 10)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    header
                    interruptionView
                    StatusAlertsF070View(alerts: SnapshotAlertsF070(snapshot: snapshot), preview: preview)
                    cards
                    bottomSections
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var header: some View {
        HStack {
            Text("状态仪表盘").font(.headline)
            if preview { SampleBadge() }
            Spacer()
            if let onDiagnostics {
                Button("查看诊断", action: onDiagnostics)
                    .disabled(preview)
                    .accessibilityIdentifier("status.openDiagnostics")
            }
            if busy {
                ProgressView("正在读取状态…").controlSize(.small)
                Button("取消读取", action: onStop)
            }
            else { Button("刷新", action: onRefresh).disabled(preview) }
        }
    }

    private func healthCard(info: StatusCardInfo) -> some View {
        StatusCard(title: "健康度", info: info) {
            ZStack(alignment: .leading) {
                if snapshot?.health_score != nil {
                    DashboardCenterpiece(page: .status, diameter: 72)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.trailing, 2)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(healthValue).font(.system(size: 33, weight: .semibold, design: .rounded).monospacedDigit())
                    if let message = snapshot?.health_score_msg, !message.isEmpty {
                        Text(message).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.trailing, snapshot?.health_score == nil ? 0 : 78)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let uptime = snapshot?.hardwareEvidence.uptime, !uptime.isEmpty {
                Text("已运行 \(uptime)").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var healthValue: String {
        guard let score = snapshot?.health_score else { return "—" }
        return score.formatted(.number.precision(.fractionLength(0)))
    }

    private func cpuCard(info: StatusCardInfo) -> some View {
        StatusCard(title: "CPU", info: info) {
            if let usage = snapshot?.cpu?.usage {
                Text(DashboardFormat.percent(usage))
                    .font(.system(size: 28, weight: .semibold, design: .rounded).monospacedDigit())
            } else {
                Text("未采集 CPU 使用率").font(.callout).foregroundStyle(.secondary)
            }
            if let perCore = snapshot?.cpu?.per_core, !perCore.isEmpty {
                coreBars(perCore)
            }
            if let summary = cpuLoadSummary {
                Text(summary).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var cpuLoadSummary: String? {
        guard let usage = snapshot?.cpu?.usage, usage.isFinite else { return nil }
        let state = usage >= 70 ? "高负载" : usage >= 30 ? "中等负载" : "低负载"
        guard let watts = snapshot?.batteryEvidence.power.systemPowerWatts else { return state }
        return "\(state) · 整机 \(watts.formatted(.number.precision(.fractionLength(0...1)))) W"
    }

    private func coreBars(_ values: [Double]) -> some View {
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                RoundedRectangle(cornerRadius: 2)
                    .fill(LinearGradient(colors: [DashboardTheme.mint, DashboardTheme.blue.opacity(0.36)],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(height: max(3, min(27, CGFloat(value / 100) * 27)))
            }
        }
        .frame(height: 27, alignment: .bottom)
        .accessibilityHidden(true)
    }

    private func memoryCard(info: StatusCardInfo) -> some View {
        StatusCard(title: "内存", info: info) {
            Text(DashboardFormat.percent(snapshot?.memory?.used_percent))
                .font(.system(size: 28, weight: .semibold, design: .rounded).monospacedDigit())
            CardTrendChart(values: trends.memory, tint: DashboardTheme.amber, range: 0...100)
            if let memory = snapshot?.memory {
                let swap = MemorySwapSummary(memory: memory).text
                if let used = memory.used {
                    Text("已用 \(DashboardFormat.bytes(used)) · \(swap)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                } else {
                    Text(swap).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
    }

    private func diskCard(info: StatusCardInfo) -> some View {
        StatusCard(title: "可用空间", info: info) {
            if let disks = snapshot?.disks, !disks.isEmpty {
                ForEach(Array(disks.enumerated()), id: \.offset) { _, disk in
                    VStack(alignment: .leading, spacing: 5) {
                        if let available = disk.available {
                            Text(DashboardFormat.bytes(available))
                                .font(.system(size: 25, weight: .semibold, design: .rounded).monospacedDigit())
                        } else {
                            Text("可用未取得").font(.title2).foregroundStyle(.secondary)
                        }
                        StatusUtilizationTrack(percent: disk.used_percent, tint: DashboardTheme.blue)
                        Text("已用 \(DashboardFormat.bytes(disk.used)) · \(DashboardFormat.percent(disk.used_percent))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("未采集卷数据").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func batteryCard(info: StatusCardInfo) -> some View {
        StatusCard(title: "电池", info: info) {
            if let evidence = snapshot?.batteryEvidence, evidence.listState == .retained,
               let row = evidence.batteries?.first {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(Self.batteryPercentText(row.percent))
                        .font(.system(size: 28, weight: .semibold, design: .rounded).monospacedDigit())
                    if let adapter = evidence.power.adapterPowerWatts {
                        HStack(spacing: 3) {
                            Image(systemName: "bolt.fill").font(.caption).accessibilityHidden(true)
                            Text("\(adapter.formatted(.number.precision(.fractionLength(0...1))))W")
                                .font(.caption.monospacedDigit())
                        }
                        .foregroundStyle(.secondary)
                    }
                }
                CardTrendChart(values: trends.battery, tint: DashboardTheme.mint)
                let footer = batteryFooter(row: row, power: evidence.power)
                if !footer.isEmpty {
                    Text(footer).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            } else {
                CardTrendChart(values: trends.battery, tint: DashboardTheme.mint)
                Text(batteryStateNote(snapshot?.batteryEvidence))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private static func batteryPercentText(_ percent: Double?) -> String {
        guard let percent, percent.isFinite else { return "电量未读取" }
        return "\(Int(percent.rounded()))%"
    }

    private func batteryFooter(row: BatteryRow, power: BatteryPowerFlow) -> String {
        var parts: [String] = []
        if let watts = power.systemPowerWatts {
            let value = watts.formatted(.number.precision(.fractionLength(0...1)))
            parts.append(row.externalConnected == true ? "电源供电 \(value) W" : "整机功耗 \(value) W")
        }
        if let status = row.status {
            parts.append(Self.batteryStatusTitle(status))
        }
        return parts.joined(separator: "，")
    }

    private static func batteryStatusTitle(_ status: String) -> String {
        switch status.lowercased() {
        case "charged": return "电池已充满"
        case "charging": return "充电中"
        case "discharging": return "电池供电"
        case "ac", "ac attached": return "外接电源"
        default: return status
        }
    }

    private func batteryStateNote(_ evidence: BatteryEvidence?) -> String {
        switch evidence?.listState {
        case .empty: return "未发现已记录的电池"
        case .unavailable, .allDropped: return "电池读数不可用"
        default: return "未取得电池读数"
        }
    }

    private func networkCard(info: StatusCardInfo) -> some View {
        StatusCard(title: "网络", info: info) {
            if let detail = snapshot?.networkDetail, let rows = detail.interfaces, !rows.isEmpty {
                let rates = NetworkAggregateRates(snapshot: snapshot)
                Text("↓ \(rates.downloadText)")
                    .font(.system(size: 22, weight: .semibold, design: .rounded).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                CardTrendChart(values: trends.rx, secondary: trends.tx, tint: DashboardTheme.blue, secondaryTint: DashboardTheme.mint)
                Text("↑ \(rates.uploadText)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            } else {
                Text("未采集实时速率与接入方式").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var processCard: some View {
        StatusCard(title: "进程", trailing: nil) {
            ProcessRankingContent(ranking: snapshot?.processRanking, preview: preview)
        }
    }
}

/// F046 · 交换空间状态。已核验的读数与不可用必须分行呈现：探针失败、旧版 schema
/// 没有标记、或 used 大于 total 都归为未核验，不把零字节当作“无交换”。
enum MemorySwapSummary: Equatable {
    case bytes(String)
    case verifiedZero
    case unavailable

    init(memory: Snapshot.Memory?) {
        guard let mem = memory, mem.swap_available == true else {
            self = .unavailable
            return
        }
        guard let total = mem.swap_total, let used = mem.swap_used else {
            self = .unavailable
            return
        }
        if used > total {
            self = .unavailable
            return
        }
        if total == 0 && used == 0 {
            self = .verifiedZero
            return
        }
        self = .bytes("交换 \(DashboardFormat.bytes(used)) / \(DashboardFormat.bytes(total))")
    }

    var text: String {
        switch self {
        case .bytes(let value): return value
        case .verifiedZero: return "交换 0 B / 0 B"
        case .unavailable: return "交换：未核验"
        }
    }
}

/// F046 · 内存压力分级。normal、warn、critical 与未知互不折叠；未知不按健康处理。
enum MemoryPressureSummary: Equatable {
    case normal, warn, critical, unknown

    init(memory: Snapshot.Memory?) {
        switch memory?.pressure {
        case "normal": self = .normal
        case "warn": self = .warn
        case "critical": self = .critical
        default: self = .unknown
        }
    }

    var text: String {
        switch self {
        case .normal: return "压力：正常"
        case .warn: return "压力：偏高"
        case .critical: return "压力：紧急"
        case .unknown: return "压力：未核验"
        }
    }

    var color: Color {
        switch self {
        case .warn: return .orange
        case .critical: return .red
        default: return .secondary
        }
    }
}

private struct StatusCardGrid: Layout {
    private let gap: CGFloat = 11

    private func metrics(width: CGFloat, subviews: Subviews) -> (widths: [CGFloat], heights: [CGFloat]) {
        let weights: [CGFloat] = width >= 740 ? [1.38, 1, 1, 1] : [1, 1]
        let available = max(0, width - CGFloat(weights.count - 1) * gap)
        let totalWeight = weights.reduce(0, +)
        let widths = weights.map { available * $0 / totalWeight }
        let heights = stride(from: 0, to: subviews.count, by: widths.count).map { start in
            let height = (0..<min(widths.count, subviews.count - start)).map { index in
                subviews[start + index].sizeThatFits(.init(width: widths[index], height: nil)).height
            }.max() ?? 0
            return max(widths.count == 4 ? 143 : 98, height)
        }
        return (widths, heights)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let width = proposal.width ?? 820
        let heights = metrics(width: width, subviews: subviews).heights
        return CGSize(width: width, height: heights.reduce(0, +) + gap * CGFloat(max(0, heights.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        let (widths, heights) = metrics(width: bounds.width, subviews: subviews)
        var y = bounds.minY
        for (row, height) in heights.enumerated() {
            var x = bounds.minX
            for (column, width) in widths.enumerated() {
                let index = row * widths.count + column
                guard index < subviews.count else { return }
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                       proposal: .init(width: width, height: height))
                x += width + gap
            }
            y += height + gap
        }
    }
}

private struct StatusCard<Content: View>: View {
    let title: String
    let trailing: String?
    let info: StatusCardInfo?
    let content: Content

    init(title: String, trailing: String? = nil, info: StatusCardInfo? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.trailing = trailing
        self.info = info
        self.content = content()
    }

    private var symbol: (String, Color) {
        switch title {
        case "健康度": ("sun.max", DashboardTheme.mint)
        case "CPU": ("cpu", DashboardTheme.mint)
        case "GPU": ("rectangle.connected.to.line.below", DashboardTheme.amber)
        case "内存": ("memorychip", DashboardTheme.amber)
        case "电池": ("battery.100", DashboardTheme.mint)
        case "可用空间": ("internaldrive", DashboardTheme.blue)
        case "网络": ("globe", DashboardTheme.blue)
        case "风扇": ("fan", DashboardTheme.amber)
        default: ("list.bullet", .secondary)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: symbol.0).foregroundStyle(symbol.1).accessibilityHidden(true)
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.84))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let info {
                    StatusInfoBadge(info: info)
                } else if let trailing {
                    Text(trailing).font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(DashboardTheme.surface, in: RoundedRectangle(cornerRadius: 5))
                }
            }
            content
        }
        .padding(13)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(DashboardTheme.surface, in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(DashboardTheme.line).allowsHitTesting(false) }
    }
}

/// 卡片右上角的信息徽标：轻点展开与右上角对应的详细读数，悬停显示同样的文本提示。
private struct StatusInfoBadge: View {
    let info: StatusCardInfo
    @State private var expanded = false

    var body: some View {
        Button {
            expanded.toggle()
        } label: {
            Text(info.badge)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(DashboardTheme.surface, in: RoundedRectangle(cornerRadius: 5))
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(DashboardTheme.line).allowsHitTesting(false) }
        }
        .buttonStyle(.plain)
        .help(info.helpText)
        .popover(isPresented: $expanded, arrowEdge: .bottom) {
            StatusInfoPopover(info: info)
        }
        .accessibilityLabel("\(info.title)：\(info.badge)")
        .accessibilityHint("打开详细读数")
        .accessibilityIdentifier("status.info.\(info.title)")
    }
}

private struct StatusInfoPopover: View {
    let info: StatusCardInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(info.title).font(.headline)
            ForEach(Array(info.rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(row.label).font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 18)
                    Text(row.value)
                        .font(.caption.monospacedDigit())
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let note = info.note {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(minWidth: 240, maxWidth: 360)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// 风扇读数由共享会话异步刷新，徽标随观察到的实测转速更新。
private struct FanStatusCard: View {
    let preview: Bool
    @ObservedObject private var session = PhysicalFanSession.shared

    var body: some View {
        StatusCard(title: "风扇", info: StatusCardInfoBuilder.fan(session.fans)) {
            PhysicalFanPanel(preview: preview)
        }
    }
}

private struct StatusUtilizationTrack: View {
    let percent: Double?
    let tint: Color

    var body: some View {
        if let percent, percent.isFinite, (0...100).contains(percent) {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(DashboardTheme.surface)
                    Capsule().fill(LinearGradient(colors: [tint.opacity(0.40), tint], startPoint: .leading, endPoint: .trailing))
                        .frame(width: geometry.size.width * percent / 100)
                }
            }
            .frame(height: 6)
            .accessibilityHidden(true)
        }
    }
}

/// F047 · 磁盘聚合读写速率展示判据。与网络汇总同一口径：线格式无法区分首样本、
/// 计数器复位与真实空闲，速率为 0 或缺读数时一律显示「未知」，不表述为空闲。
struct DiskIORates: Equatable {
    let readText: String
    let writeText: String
    let hasReading: Bool

    init(diskIO: Snapshot.DiskIO?) {
        readText = Self.rateText(diskIO?.readRateMBs)
        writeText = Self.rateText(diskIO?.writeRateMBs)
        hasReading = diskIO?.readRateMBs != nil || diskIO?.writeRateMBs != nil
    }

    private static func rateText(_ mebibytesPerSecond: Double?) -> String {
        guard let rate = mebibytesPerSecond, rate > 0 else { return "未知" }
        let value: Double
        let unit: String
        if rate >= 1 {
            (value, unit) = (rate, "MiB/s")
        } else if rate >= 1.0 / 1024 {
            (value, unit) = (rate * 1024, "KiB/s")
        } else {
            (value, unit) = (rate * 1_048_576, "B/s")
        }
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2))
        let number = value < 0.01 ? "<\(0.01.formatted(format))" : value.formatted(format)
        return "\(number) \(unit)"
    }
}

/// F045 · GPU 证据卡。只渲染快照已有的名称、核心数、负载与在役内存；频率、
/// 封装功耗与温度无已验证的非提权来源，不出数，也不把分配量当成显存总量。
private struct GPUEvidenceCard: View {
    let gpus: [Snapshot.GPU]?
    let info: StatusCardInfo
    var trend: [Double] = []

    private var row: Snapshot.GPU? { gpus?.first }
    private var hasReading: Bool {
        row?.name != nil || row?.usagePercent != nil || row?.memoryUsed != nil || row?.coreCount != nil
    }

    private static func loadStateTitle(_ usage: Double) -> String {
        usage >= 70 ? "高负载" : usage >= 30 ? "中等负载" : "低负载"
    }

    var body: some View {
        StatusCard(title: "GPU", info: info) {
            if let row, hasReading {
                if let usage = row.usagePercent {
                    Text(DashboardFormat.percent(usage))
                        .font(.system(size: 28, weight: .semibold, design: .rounded).monospacedDigit())
                    CardTrendChart(values: trend, tint: DashboardTheme.amber, range: 0...100)
                    Text(Self.loadStateTitle(usage)).font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("未采集 GPU 使用率").font(.callout).foregroundStyle(.secondary)
                }
            } else {
                Text("未采集 GPU 负载与频率").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
