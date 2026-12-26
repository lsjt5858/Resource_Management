import ResourceCore
import SwiftUI

/// Snapshot traffic and a separate, explicitly started system speed measurement.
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
    @StateObject private var session = SpeedTestSession()

    private var tabs: [DesktopPage] { DesktopPage.networkTabs }

    private let panelWidth: CGFloat = 520

    var body: some View {
        ScrollView {
            VStack {
                VStack(alignment: .leading, spacing: 20) {
                    tabStrip
                    switch active {
                    case .network: networkBody
                    case .speed: SpeedMeasurementPanel(session: session, preview: preview)
                    default: EmptyView()
                    }
                }
                .padding(24)
                .frame(maxWidth: panelWidth)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.secondary.opacity(0.18)))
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
        .onChange(of: active) { _, route in if route != .speed { session.cancel() } }
        .onDisappear { session.cancel() }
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
            Label(active == .speed ? "系统测速" : "网络流量", systemImage: active == .speed ? "gauge.with.dots.needle.67percent" : "waveform.path.ecg")
                .font(.caption.weight(.medium)).foregroundStyle(.secondary)
        }
    }

    private var networkBody: some View {
        let rates = NetworkAggregateRates(snapshot: snapshot)
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("网络流量").font(.title2.bold())
                Spacer()
                Button("前往状态页") { if let onOpenStatus { onOpenStatus() } else { navigate(.status) } }
                    .buttonStyle(.link).accessibilityIdentifier("network.openStatus")
            }
            if let interruption {
                Text((interruption == .failed ? "快照刷新失败" : "快照读取已取消") + (snapshot == nil ? "，暂无汇总速率。" : "，仍显示上次快照。"))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text(snapshot?.collected_at.map { "快照：\($0)" } ?? "暂无采集时间；可从状态页读取快照。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                rateCard(name: "下载", rate: rates.downloadText, color: .blue)
                rateCard(name: "上传", rate: rates.uploadText, color: .green)
            }
            NetworkSnapshotDetails(detail: snapshot?.networkDetail, samples: networkSamples)
            Button { navigate(.speed) } label: {
                Label("测量网络速度", systemImage: "speedometer")
            }.buttonStyle(.bordered).frame(maxWidth: .infinity)
            Divider()
            processList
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
                Text("下载").frame(width: 82, alignment: .trailing).foregroundStyle(.blue)
                Text("上传").frame(width: 82, alignment: .trailing).foregroundStyle(.green)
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

    private static func rate(_ bytes: Double) -> String {
        if bytes >= 1_000_000 { return String(format: "%.1f MB/s", bytes / 1_000_000) }
        return String(format: "%.1f KB/s", bytes / 1000)
    }
}

struct SpeedMeasurementPanel: View {
    @ObservedObject var session: SpeedTestSession
    let preview: Bool

    var body: some View {
        let speed = session.displayedSpeed
        return VStack(spacing: 18) {
            Image(systemName: "gauge.with.dots.needle.67percent")
                .font(.system(size: 54, weight: .light)).foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text(session.phase.title).font(.title2.bold())
            if let start = session.startedAt, session.phase == .running {
                TimelineView(.periodic(from: start, by: 1)) { context in
                    Text("已用 \(max(0, Int(context.date.timeIntervalSince(start)))) 秒")
                        .monospacedDigit()
                }.font(.callout).foregroundStyle(.secondary)
            } else {
                Text(session.phase.caption).font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 0) {
                metric("↓ 下载", speed?.down.map { $0 / 1_000_000 }, "Mbps", .blue)
                Divider()
                metric("↑ 上传", speed?.up.map { $0 / 1_000_000 }, "Mbps", .green)
                Divider()
                metric("基础延迟", speed?.latency, "ms", .secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 13).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            if session.phase != .running, let last = session.last {
                Text("最近成功测速 · \(last.date.formatted(date: .abbreviated, time: .standard))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button {
                if session.phase == .running { session.cancel() }
                else { session.start() }
            } label: {
                Text(session.phase == .running ? "取消测速" : session.phase == .idle ? "开始测速" : "重新测速")
                    .frame(minWidth: 86)
            }
            .buttonStyle(.borderedProminent).controlSize(.large).disabled(preview)
            .accessibilityIdentifier(session.phase == .running ? "speed.cancel" : "speed.start")
            Text("测速使用 macOS 系统服务，会产生网络流量。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center).padding(.vertical, 12).frame(maxWidth: .infinity)
    }

    private func metric(_ title: String, _ value: Double?, _ unit: String, _ color: Color) -> some View {
        VStack(spacing: 5) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(color)
            Text(value.map { $0.formatted(.number.precision(.fractionLength(unit == "ms" ? 0 : 1))) } ?? "—")
                .font(.system(size: 25, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(unit).font(.caption2).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity).accessibilityElement(children: .combine)
    }

}

@MainActor
final class SpeedTestSession: ObservableObject {
    enum Phase {
        case idle, running, complete, cancelled, failed
        var title: String {
            switch self {
            case .idle: "测量当前连接"
            case .running: "正在测速"
            case .complete: "测速完成"
            case .cancelled: "已取消测速"
            case .failed: "本次测速未完成"
            }
        }
        var caption: String {
            switch self {
            case .idle: "同时测量下载、上传和基础延迟。"
            case .complete: "以下为本次连接的实测结果。"
            case .cancelled: "可以随时重新开始。"
            case .failed: "请检查网络连接后重试。"
            case .running: ""
            }
        }
    }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var last: (date: Date, speed: NetworkMeasurements.Speed)?
    @Published private(set) var live: NetworkMeasurements.Speed?
    var displayedSpeed: NetworkMeasurements.Speed? { phase == .running ? live : last?.speed }
    private(set) var startedAt: Date?
    private var job: Task<Void, Never>?
    private var ticket = UUID()

    @discardableResult
    func start(_ measure: @escaping @MainActor (@escaping NetworkMeasurements.SampleHandler) async throws -> NetworkMeasurements.Speed =
               { report in try await NetworkMeasurements.speed(onSample: report) }) -> Task<Void, Never>? {
        guard phase != .running else { return nil }
        let id = UUID()
        ticket = id
        startedAt = Date()
        live = nil
        phase = .running
        let task = Task { @MainActor in
            do {
                try Task.checkCancellation()
                let result = try await measure { [weak self] sample in
                    await self?.accept(sample, ticket: id)
                }
                guard ticket == id else { return }
                last = (Date(), result)
                phase = .complete
            } catch {
                guard ticket == id else { return }
                phase = error is CancellationError ? .cancelled : .failed
            }
            live = nil
            job = nil
        }
        job = task
        return task
    }

    private func accept(_ sample: NetworkMeasurements.Speed, ticket id: UUID) {
        guard phase == .running, ticket == id else { return }
        live = sample
    }

    func cancel() {
        guard phase == .running else { return }
        ticket = UUID()
        job?.cancel()
        job = nil
        live = nil
        phase = .cancelled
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
