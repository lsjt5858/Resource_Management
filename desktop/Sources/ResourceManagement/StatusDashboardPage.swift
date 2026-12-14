import ResourceCore
import SwiftUI

/// Status dashboard (reference 06). Only supported snapshot evidence is rendered;
/// GPU, host battery, live network rates and fan telemetry stay separate placeholders.
struct StatusDashboardPage: View {
    let preview: Bool
    let busy: Bool
    let snapshot: Snapshot?
    let onRefresh: () -> Void
    let onStop: () -> Void

    @State private var showHealthExplanation = false
    var previewHealthExpanded = false
    var onDiagnostics: (() -> Void)? = nil

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12),
                           GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                StatusAlertsF070View(alerts: SnapshotAlertsF070(snapshot: snapshot), preview: preview)
                LazyVGrid(columns: columns, spacing: 12) {
                    healthCard
                    cpuCard
                    PlaceholderStatusCard(title: "GPU", note: "未采集 GPU 负载与频率")
                    memoryCard
                    PlaceholderStatusCard(title: "电池", note: "未采集电量、循环次数与功率")
                    diskCard
                    PlaceholderStatusCard(title: "网络", note: "未采集实时速率与接入方式")
                    PlaceholderStatusCard(title: "风扇", note: "未采集转速与温度")
                }
                if let breakdown = snapshot?.healthBreakdown {
                    DisclosureGroup(isExpanded: preview && previewHealthExpanded ? .constant(true) : $showHealthExplanation) {
                        HealthBreakdownView(breakdown: breakdown)
                            .padding(.top, 8)
                    } label: {
                        HStack(spacing: 8) {
                            Text("查看健康评分依据").font(.callout)
                            PlaceholderBadge(text: "待对图")
                        }
                    }
                }
                processCard
                StatusCard(title: "蓝牙配件电量", trailing: "待对图") {
                    BluetoothAccessoryContent(accessories: snapshot?.bluetooth)
                }
            }
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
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
            if busy { Button("取消读取", action: onStop) }
            else { Button("刷新", action: onRefresh).disabled(preview) }
        }
    }

    private var healthCard: some View {
        StatusCard(title: "健康分", trailing: snapshot?.health_score == nil ? "未评定" : nil) {
            Text(healthValue).font(.title.monospacedDigit())
            if let collected = snapshot?.collected_at {
                Text("快照：\(collected)").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var healthValue: String {
        guard let score = snapshot?.health_score else { return "—" }
        return score.formatted(.number.precision(.fractionLength(0)))
    }

    private var cpuCard: some View {
        StatusCard(title: "CPU", trailing: nil) {
            Text(DashboardFormat.percent(snapshot?.cpu?.usage))
                .font(.title2.monospacedDigit())
            if let cores = snapshot?.cpu?.logical_cpu {
                Text("\(cores) 个逻辑核心").font(.caption).foregroundStyle(.secondary)
            }
            if let perCore = snapshot?.cpu?.per_core, !perCore.isEmpty {
                coreBars(perCore)
            }
            CpuCoreEvidenceContent(cpu: snapshot?.cpu)
        }
    }

    private func coreBars(_ values: [Double]) -> some View {
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.green.opacity(0.7))
                    .frame(width: 8, height: max(4, min(28, CGFloat(value / 100) * 28)))
            }
        }
        .padding(.top, 4)
    }

    private var memoryCard: some View {
        StatusCard(title: "内存", trailing: nil) {
            Text(DashboardFormat.percent(snapshot?.memory?.used_percent))
                .font(.title2.monospacedDigit())
            if let used = snapshot?.memory?.used {
                Text("已用 \(DashboardFormat.bytes(used))").font(.caption).foregroundStyle(.secondary)
            }
            MemoryBreakdownF046(memory: snapshot?.memory)
            Text(MemoryCompressionSummary(memory: snapshot?.memory).text)
                .font(.caption).foregroundStyle(.secondary)
            Text(MemorySwapSummary(memory: snapshot?.memory).text)
                .font(.caption).foregroundStyle(.secondary)
            Text(MemoryPressureSummary(memory: snapshot?.memory).text)
                .font(.caption).foregroundStyle(MemoryPressureSummary(memory: snapshot?.memory).color)
        }
    }

    private var diskCard: some View {
        StatusCard(title: "可用空间", trailing: nil) {
            if let disks = snapshot?.disks, !disks.isEmpty {
                ForEach(Array(disks.enumerated()), id: \.offset) { _, disk in
                    let free = disk.total >= disk.used ? disk.total - disk.used : 0
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(DashboardFormat.bytes(free)).font(.title2.monospacedDigit())
                            Spacer()
                            Text(disk.mount).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                        }
                        Text("已用 \(DashboardFormat.bytes(disk.used)) · \(DashboardFormat.percent(disk.used_percent))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("未采集卷数据").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var processCard: some View {
        StatusCard(title: "CPU 进程榜（最多 5 项）", trailing: "待对图") {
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

private struct StatusCard<Content: View>: View {
    let title: String
    let trailing: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.subheadline.weight(.medium))
                Spacer()
                if let trailing { Text(trailing).font(.caption).foregroundStyle(.secondary) }
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct PlaceholderStatusCard: View {
    let title: String
    let note: String

    var body: some View {
        StatusCard(title: title, trailing: "未采集") {
            Text(note).font(.callout).foregroundStyle(.secondary)
        }
    }
}
