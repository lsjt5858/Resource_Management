import ResourceCore
import SwiftUI

/// In-app, read-only mirror of the menu-bar status panel (reference image 11).
/// It reuses one existing `Snapshot`; fields the snapshot does not carry are
/// marked 未采集. This view never registers a background agent, a system menu
/// bar item or a notification observer.
struct MenuPanelAuxiliaryView: View {
    let snapshot: Snapshot?

    @AppStorage(MenuPanelCustomization.preferenceKey) private var customization = MenuPanelCustomization.standard

    private let panelWidth: CGFloat = 420

    var body: some View {
        ScrollView {
            VStack {
                VStack(alignment: .leading, spacing: 16) {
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
    }

    private var standardCards: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            cpuCard
            PlaceholderCard(title: "GPU", note: "未采集 GPU 负载与频率")
            memoryCard
            diskCard
            PlaceholderCard(title: "网络", note: "未采集实时速率与接入方式")
            PlaceholderCard(title: "风扇", note: "未采集转速与温度")
            PlaceholderCard(title: "电池", note: "未采集电量、循环与功率")
            processCard
        }
    }

    private var customizedPanel: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("自定义状态面板").font(.headline)
                if let collected = snapshot?.collected_at {
                    chip("快照 \(collected)")
                } else if snapshot == nil {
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
        let reading = indicator.reading(in: snapshot)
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
                if let cores = snapshot?.cpu?.logical_cpu {
                    chip("\(cores) 个逻辑核心")
                }
                if let total = snapshot?.memory?.total {
                    chip(AuxiliaryFormat.bytes(total))
                }
                if let collected = snapshot?.collected_at {
                    chip("快照 \(collected)")
                }
            }
        }
    }

    private var healthText: String {
        guard let score = snapshot?.health_score else { return "未评定" }
        return score.formatted(.number.precision(.fractionLength(0)))
    }

    private var healthLabel: String {
        snapshot?.health_score == nil ? "暂无快照" : "健康分"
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
                Text(AuxiliaryFormat.percent(snapshot?.cpu?.usage))
                    .font(.title2.monospacedDigit())
                if let cores = snapshot?.cpu?.logical_cpu {
                    Text("\(cores) 个逻辑核心").font(.caption).foregroundStyle(.secondary)
                }
                if let perCore = snapshot?.cpu?.per_core, !perCore.isEmpty {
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
                Text(AuxiliaryFormat.percent(snapshot?.memory?.used_percent))
                    .font(.title2.monospacedDigit())
                if let used = snapshot?.memory?.used, let total = snapshot?.memory?.total {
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
                if let disks = snapshot?.disks, !disks.isEmpty {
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
            VStack(alignment: .leading, spacing: 6) {
                Text("未采集进程排行。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("内存与 CPU 占用列表暂不在快照字段内。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .gridCellColumns(2)
    }

    private var footnote: some View {
        Text("应用内只读预览：数据来自单次快照；未注册后台监控、通知或系统菜单栏，也不执行进程退出、权限申请或风扇/电源调节。")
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
