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
    var networkSamples: [NetworkTrendSeries.Sample] = []
    var preview = false
    @State private var processRates: [NetworkMeasurements.ProcessRate]?
    @State private var processFailed = false
    @State private var speed: NetworkMeasurements.Speed?
    @State private var speedIssue: String?
    @State private var testingSpeed = false
    @State private var speedTask: Task<Void, Never>?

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
        .task(id: active) {
            guard !preview, active == .network else { return }
            while !Task.isCancelled {
                do {
                    let rows = try await NetworkMeasurements.processRates()
                    try Task.checkCancellation(); processRates = rows; processFailed = false
                } catch {
                    if Task.isCancelled { return }
                    processRates = nil; processFailed = true
                }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        .onChange(of: active) { _, route in if route != .speed { speedTask?.cancel() } }
        .onDisappear { speedTask?.cancel() }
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
                .modifier(SiblingNavigation(tab: tab, active: active, group: tabs, navigate: navigate))
                .accessibilityAddTraits(active == tab ? .isSelected : [])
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
            NetworkSnapshotDetails(detail: snapshot?.networkDetail, samples: networkSamples)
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

    private var processList: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("进程").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text("下载").font(.caption).foregroundStyle(.secondary)
                Text("上传").font(.caption).foregroundStyle(.secondary)
            }
            Divider().opacity(0.4)
            if let rows = processRates, !rows.isEmpty {
                ForEach(rows.prefix(12)) { row in
                    HStack(spacing: 8) {
                        Image(systemName: "network").foregroundStyle(.secondary)
                        Text(row.name).font(.callout.weight(.medium)).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(Self.rate(row.receive)).frame(width: 82, alignment: .trailing)
                        Text(Self.rate(row.send)).frame(width: 82, alignment: .trailing)
                    }
                    .font(.caption.monospacedDigit()).padding(.vertical, 5)
                }
            } else {
                Text(preview ? "预览不读取本机进程。" : processFailed ? "系统未返回可读取的进程流量；正在等待下一次采样。" : processRates == nil ? "正在采集进程上下行…" : "当前没有可比较的进程采样。")
                    .font(.callout).foregroundStyle(.secondary).padding(.vertical, 12)
            }
        }
    }

    private var speedBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("网络测速", systemImage: "gauge").font(.headline)
            Text("使用 macOS 系统测速服务，测试会产生网络流量。只在点击后运行，不保存连接详情。")
                .font(.callout).foregroundStyle(.secondary)
            if let speed {
                HStack(spacing: 10) {
                    rateCard(name: "下载", rate: Self.throughput(speed.down), color: .blue)
                    rateCard(name: "上传", rate: Self.throughput(speed.up), color: .green)
                }
                if let latency = speed.latency { Text("基础延时 \(latency.formatted(.number.precision(.fractionLength(0)))) ms").font(.caption.monospacedDigit()) }
            }
            if let speedIssue { Text(speedIssue).font(.caption).foregroundStyle(.orange) }
            HStack {
                Button(testingSpeed ? "正在测试…" : "开始测速", action: startSpeed)
                    .disabled(preview || testingSpeed).accessibilityIdentifier("speed.start")
                if testingSpeed {
                    ProgressView().controlSize(.small)
                    Button("取消") { speedTask?.cancel() }
                }
            }
            Button("返回网络汇总") { navigate(.network) }
        }
    }

    private func startSpeed() {
        guard !preview, !testingSpeed else { return }
        testingSpeed = true; speedIssue = nil
        speedTask = Task { @MainActor in
            defer { testingSpeed = false; speedTask = nil }
            do {
                let result = try await NetworkMeasurements.speed()
                try Task.checkCancellation(); speed = result
            } catch is CancellationError { speedIssue = "已取消测速。" }
            catch { speedIssue = "本次测速未取得可用结果。请检查网络后重试。" }
        }
    }

    private static func throughput(_ bits: Double?) -> String {
        bits.map { ($0 / 1_000_000).formatted(.number.precision(.fractionLength(1))) + " Mbps" } ?? "未采集"
    }
    private static func rate(_ bytes: Double) -> String {
        if bytes >= 1_000_000 { return String(format: "%.1f MB/s", bytes / 1_000_000) }
        return String(format: "%.1f KB/s", bytes / 1000)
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
