import ResourceCore
import SwiftUI

/// In-app, read-only mirror of the menu-bar status panel (reference image 11).
/// It reuses one existing `Snapshot`; fields the snapshot does not carry are
/// marked 未采集. This view never registers a background agent, a system menu
/// bar item or a notification observer.
struct MenuPanelAuxiliaryView: View {
    let snapshot: Snapshot?
    var preview = false
    @State private var liveSnapshot: Snapshot?
    @State private var loading = false
    @State private var readIssue: String?
    @State private var revision = 0
    private var displayed: Snapshot? { liveSnapshot ?? snapshot }

    @AppStorage(MenuPanelCustomization.preferenceKey) private var customization = MenuPanelCustomization.standard

    private let panelWidth: CGFloat = 420

    var body: some View {
        ScrollView {
            VStack {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("状态快照").font(.headline)
                        Spacer()
                        Button(loading ? "正在读取…" : "刷新快照") { revision += 1 }
                            .disabled(preview || loading).accessibilityIdentifier("menuPanel.refresh")
                    }
                    if let readIssue { Text(readIssue).font(.caption).foregroundStyle(.orange) }
                    if customization.isEnabled {
                        customizedPanel
                    } else {
                        header
                        standardCards
                    }
                    footnote
                }
                .padding(24)
                .frame(maxWidth: panelWidth)
                .background(RoundedRectangle(cornerRadius: 16).fill(.quaternary))
            }
            .frame(maxWidth: .infinity)
            .padding(24)
        }
        .task(id: revision) { await load() }
    }

    private func load() async {
        guard !preview, revision > 0 || snapshot == nil else { return }
        loading = true; readIssue = nil
        defer { loading = false }
        do {
            let value = try await ReadOnlyCLI.locate().status()
            try Task.checkCancellation(); liveSnapshot = value
        } catch { if !Task.isCancelled { readIssue = "无法读取状态快照；请检查本地状态工具后重试。" } }
    }

    private var metrics: MenuPanelMetrics { MenuPanelMetrics(snapshot: displayed) }

    private var standardCards: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            cpuCard
            gpuCard
            memoryCard
            diskCard
            networkCard
            fanCard
            batteryCard
            processCard
        }
    }

    private var gpuCard: some View {
        PanelCard(title: "GPU", trailing: nil) {
            if let usage = metrics.gpuUsagePercent {
                Text(AuxiliaryFormat.percent(usage))
                    .font(.title2.monospacedDigit())
                if let name = metrics.gpuName {
                    Text(name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            } else {
                Text("未采集 GPU 负载").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var networkCard: some View {
        PanelCard(title: "网络", trailing: nil) {
            if metrics.networkInterfaces.isEmpty {
                Text("未采集实时速率").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(Array(metrics.networkInterfaces.prefix(2).enumerated()), id: \.offset) { _, iface in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(iface.name).font(.caption.weight(.medium))
                        Text("↓ \(Self.rate(iface.rxRateMBs)) · ↑ \(Self.rate(iface.txRateMBs))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var fanCard: some View {
        PanelCard(title: "风扇", trailing: nil) {
            if let rpm = metrics.fanRPM {
                Text("\(rpm) RPM").font(.title2.monospacedDigit())
                Text("来自状态快照").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("未采集风扇转速").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var batteryCard: some View {
        PanelCard(title: "电池", trailing: nil) {
            if let percent = metrics.batteryPercent {
                Text(AuxiliaryFormat.percent(percent))
                    .font(.title2.monospacedDigit())
                HStack(spacing: 6) {
                    if let status = metrics.batteryStatus { Text(status) }
                    if let cycles = metrics.batteryCycles { Text("循环 \(cycles)") }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                Text("未采集电池电量").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private static func rate(_ value: Double?) -> String {
        guard let value else { return "未采集" }
        return String(format: "%.2f MB/s", value)
    }

    private var customizedPanel: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("自定义状态面板").font(.headline)
                if let collected = displayed?.collected_at {
                    chip("快照 \(collected)")
                } else if displayed == nil {
                    Text("暂无快照").font(.caption).foregroundStyle(.secondary)
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 12, alignment: .top),
                                    count: customization.columnCount), spacing: 12) {
                ForEach(customization.indicators, id: \.self) { indicator in
                    indicatorCard(indicator)
                }
            }
        }
    }

    private func indicatorCard(_ indicator: MenuPanelCustomization.Indicator) -> some View {
        let reading = indicator.reading(in: displayed)
        let value = indicator == .health
            ? reading?.formatted(.number.precision(.fractionLength(0))) ?? "未采集"
            : AuxiliaryFormat.percent(reading)
        return VStack(alignment: .leading, spacing: 6) {
            Text(indicator.title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.monospacedDigit())
        }
        .lineLimit(1)
        .minimumScaleFactor(0.72)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(healthText).font(.title.monospacedDigit())
                Text(healthLabel).font(.headline).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                if let cores = displayed?.cpu?.logical_cpu {
                    chip("\(cores) 个逻辑核心")
                }
                if let total = displayed?.memory?.total {
                    chip(AuxiliaryFormat.bytes(total))
                }
                if let collected = displayed?.collected_at {
                    chip("快照 \(collected)")
                }
            }
        }
    }

    private var healthText: String {
        guard let score = displayed?.health_score else { return "未评定" }
        return score.formatted(.number.precision(.fractionLength(0)))
    }

    private var healthLabel: String {
        displayed?.health_score == nil ? "暂无快照" : "健康分"
    }

    private func chip(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(.quaternary))
    }

    private var cpuCard: some View {
        PanelCard(title: "CPU", trailing: nil) {
            VStack(alignment: .leading, spacing: 6) {
                Text(AuxiliaryFormat.percent(displayed?.cpu?.usage))
                    .font(.title2.monospacedDigit())
                if let cores = displayed?.cpu?.logical_cpu {
                    Text("\(cores) 个逻辑核心").font(.caption).foregroundStyle(.secondary)
                }
                if let perCore = displayed?.cpu?.per_core, !perCore.isEmpty {
                    Text(perCore.enumerated().map { "\($0.offset + 1):\(AuxiliaryFormat.percentValue($0.element))%" }.joined(separator: " · "))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
    }

    private var memoryCard: some View {
        PanelCard(title: "内存", trailing: nil) {
            VStack(alignment: .leading, spacing: 6) {
                Text(AuxiliaryFormat.percent(displayed?.memory?.used_percent))
                    .font(.title2.monospacedDigit())
                if let used = displayed?.memory?.used, let total = displayed?.memory?.total {
                    Text("\(AuxiliaryFormat.bytes(used)) / \(AuxiliaryFormat.bytes(total))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var diskCard: some View {
        PanelCard(title: "磁盘卷 · 已用 / 总量", trailing: nil) {
            VStack(alignment: .leading, spacing: 6) {
                if let disks = displayed?.disks, !disks.isEmpty {
                    ForEach(Array(disks.enumerated()), id: \.offset) { _, disk in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(disk.mount).lineLimit(1)
                                Spacer()
                                Text("\(AuxiliaryFormat.bytes(disk.used)) / \(AuxiliaryFormat.bytes(disk.total))")
                                    .font(.caption).monospacedDigit()
                            }
                            if let free = disk.total >= disk.used ? disk.total - disk.used : nil {
                                Text("可用 \(AuxiliaryFormat.bytes(free))")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                } else {
                    Text("未采集卷数据").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var processCard: some View {
        PanelCard(title: "高占用进程", trailing: nil) {
            if metrics.processRows.isEmpty {
                Text("未采集进程排行。").font(.callout).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(metrics.processRows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 8) {
                            Text(row.name ?? "名称未采集").lineLimit(1)
                            Spacer(minLength: 4)
                            Text("CPU \(DashboardFormat.percent(row.cpuPercent))")
                            Text("PID \(row.pid)")
                        }
                        .font(.caption.monospacedDigit())
                    }
                }
            }
        }
        .gridCellColumns(2)
    }

    private var footnote: some View {
        Text("应用内只读预览：数据来自单次快照；系统菜单栏驻留可在设置中开启，不在此页面执行进程退出、权限申请或风扇/电源调节。")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}

private struct PanelCard<Content: View>: View {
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

private struct PlaceholderCard: View {
    let title: String
    let note: String

    var body: some View {
        PanelCard(title: title, trailing: "未采集") {
            Text(note).font(.callout).foregroundStyle(.secondary)
        }
    }
}
