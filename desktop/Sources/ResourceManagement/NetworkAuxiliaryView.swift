import ResourceCore
import SwiftUI

/// Network traffic from the already-loaded status snapshot, alongside the
/// existing placeholders for per-process traffic and speed testing.
struct NetworkAuxiliaryView: View {
    let active: DesktopPage
    let snapshot: Snapshot?
    let navigate: (DesktopPage) -> Void
    var interruption: Dashboard.ReadInterruption? = nil
    var onOpenStatus: (() -> Void)? = nil

    private var tabs: [DesktopPage] { DesktopPage.networkTabs }

    private let panelWidth: CGFloat = 420

    var body: some View {
        ScrollView {
            VStack {
                VStack(alignment: .leading, spacing: 20) {
                    tabStrip
                    switch active {
                    case .network: networkBody
                    case .speed: speedBody
                    default: EmptyView()
                    }
                }
                .padding(24)
                .frame(maxWidth: panelWidth)
                .background(RoundedRectangle(cornerRadius: 16).fill(.quaternary))
            }
            .frame(maxWidth: .infinity)
            .padding(24)
        }
    }

    private var tabStrip: some View {
        HStack(spacing: 8) {
            ForEach(tabs, id: \.self) { tab in
                Button {
                    navigate(tab)
                } label: {
                    Text(tab == .network ? "网络" : "测速")
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("route.\(tab.rawValue)")
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(tab == active ? Color.primary.opacity(0.12) : Color.clear)
                )
                .foregroundStyle(tab == active ? Color.primary : Color.secondary)
            }
            Spacer()
        }
    }

    private var networkBody: some View {
        let rates = NetworkAggregateRates(snapshot: snapshot)
        return VStack(alignment: .leading, spacing: 16) {
            legend
            Text(snapshot?.collected_at.map { "快照：\($0)" } ?? "最近一次状态快照的汇总速率")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let interruption {
                let message = interruption == .failed ? "状态刷新失败" : "状态读取已取消"
                Text(snapshot == nil ? message + "，暂无汇总速率。" : message + "，以下仍是上次快照。")
                    .font(.caption).foregroundStyle(.secondary)
            } else if snapshot == nil {
                Text("尚无状态快照。网络页不会自行开始测量。").font(.caption).foregroundStyle(.secondary)
            }
            Button(snapshot == nil ? "前往状态页读取快照" : "前往状态页刷新快照") {
                if let onOpenStatus { onOpenStatus() } else { navigate(.status) }
            }
            .accessibilityIdentifier("network.openStatus")
            HStack(spacing: 12) {
                rateCard(name: "下载", rate: rates.downloadText, color: .blue)
                rateCard(name: "上传", rate: rates.uploadText, color: .green)
            }
            chartPlaceholder
            processList
        }
    }

    private var legend: some View {
        HStack(spacing: 20) {
            LabeledDot(color: .blue, text: "下载")
            LabeledDot(color: .green, text: "上传")
        }
    }

    private func rateCard(name: String, rate: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(name).font(.caption).foregroundStyle(.secondary)
            }
            Text(rate)
                .font(.title.monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
    }

    private var chartPlaceholder: some View {
        RoundedRectangle(cornerRadius: 10)
            .strokeBorder(.secondary.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
            .frame(height: 150)
            .overlay(Text("暂无速率曲线").font(.callout).foregroundStyle(.secondary))
            .accessibilityLabel("暂无速率曲线")
    }

    private var processList: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("进程").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text("下载").font(.caption).foregroundStyle(.secondary)
                Text("上传").font(.caption).foregroundStyle(.secondary)
            }
            Divider().opacity(0.4)
            Text("未采集到按进程的网络数据。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.vertical, 12)
        }
    }

    private var speedBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("测速未接入", systemImage: "gauge")
                .font(.headline)
            Text("当前不能发起测速，也没有延时和历史结果。已有上传和下载汇总可在「网络」查看。")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button("返回网络汇总") { navigate(.network) }
        }
    }
}

private struct LabeledDot: View {
    let color: Color
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text).font(.callout)
        }
    }
}

/// Shared neutral badge used by placeholder surfaces.
struct PlaceholderBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Capsule().strokeBorder(.secondary.opacity(0.3)))
    }
}
