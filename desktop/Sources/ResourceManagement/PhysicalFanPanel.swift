import SwiftUI
import ResourceCore

@MainActor final class PhysicalFanSession: ObservableObject {
    static let shared = PhysicalFanSession()
    @Published private(set) var fans: [PhysicalFan] = []
    @Published private(set) var readIssue: String?
    @Published private(set) var message: String?
    @Published private(set) var requestedTier: FanBurst.Tier?
    @Published private(set) var restoring = false
    private var engine: URL?
    private var inFlight = false
    func refresh() async {
        guard !inFlight else { return }; inFlight = true; defer { inFlight = false }
        do {
            if engine == nil {
                guard let candidate = FanBurst.locate(), try await Task.detached(operation: { try PhysicalFanEngine.verified(candidate) }).value else { throw FanBurst.Failure.unavailable }
                engine = candidate
            }
            guard let engine else { throw FanBurst.Failure.unavailable }
            let values = try await PhysicalFanEngine.sample(engine)
            try Task.checkCancellation(); fans = values; readIssue = values.isEmpty ? "未检测到可读风扇。" : nil
        } catch is CancellationError { }
        catch { fans = []; readIssue = "无法读取风扇；请核对 Apple Silicon 机型与随包风扇组件。" }
    }
    var automatic: Bool { !fans.isEmpty && fans.allSatisfy { $0.controlMode == .auto || $0.controlMode == .system } }
    var allAuto: Bool { !fans.isEmpty && fans.allSatisfy { $0.controlMode == .auto } }
    var systemManaged: Bool { fans.contains { $0.controlMode == .system } }
    var verifiedTier: FanBurst.Tier? {
        guard let requestedTier, requestedTier.matchesReadback(fans) else { return nil }
        return requestedTier
    }
    var restoringAvailable: Bool { requestedTier == nil && !restoring && (!automatic && !fans.isEmpty || needsRestoreCheck) }
    func canBoost(_ tier: FanBurst.Tier) -> Bool {
        requestedTier == nil && !restoring && readIssue == nil && tier.canApply(to: fans)
    }
    private var needsRestoreCheck = false
    func start(_ request: FanBurst.Request) {
        guard let engine else { return }
        switch request {
        case .boost(let tier): guard canBoost(tier) else { return }; requestedTier = tier
        case .restore: guard restoringAvailable else { return }; restoring = true
        }
        message = "等待系统授权；以硬件回读为准。"
        Task {
            do {
                try await FanBurst.run(request, engine: engine)
                needsRestoreCheck = false
                switch request {
                case .boost:
                    message = "已验证目标档位并交回 macOS；目标转速不等于实测转速。"
                case .restore:
                    message = "已回读确认：风扇由 macOS 自动控制。"
                }
            } catch {
                let failure = error as? FanBurst.Failure ?? .unconfirmed
                switch failure {
                case .interrupted, .restoreNotConfirmed, .unconfirmed: needsRestoreCheck = true
                case .writeFailed, .modeNotConfirmed, .targetNotConfirmed: needsRestoreCheck = false
                default: break
                }
                message = failure.detail
            }
            switch request { case .boost: requestedTier = nil; case .restore: restoring = false }
            await refresh()
        }
    }
}

struct FanRotor: View {
    let speed: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @Environment(\.dashboardDecorationVisible) private var visible
    @State private var angle = 0.0
    @State private var anchor = Date()
    private var rate: Double { visible && !reduceMotion && phase == .active ? speed : 0 }
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0/30, paused: rate == 0)) { clock in
            Image(systemName: "fanblades.fill").resizable().scaledToFit()
                .foregroundStyle(.cyan).rotationEffect(.degrees(angle + max(0,clock.date.timeIntervalSince(anchor))*rate*360))
        }.frame(width: 22,height: 22).accessibilityHidden(true)
        .onChange(of: rate) { old, _ in
            let now = Date(); angle = (angle + max(0,now.timeIntervalSince(anchor))*old*360).truncatingRemainder(dividingBy:360); anchor=now
        }
    }
}

struct PhysicalFanPanel: View {
    let preview: Bool
    var controls = true
    @ObservedObject private var session = PhysicalFanSession.shared
    @Environment(\.dashboardDecorationVisible) private var visible
    @State private var pendingTier: FanBurst.Tier?
    @State private var showConfirmation = false
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if preview { Text("预览不读取或调节硬件").font(.caption) }
            else {
                if let issue = session.readIssue { Text(issue).font(.caption).foregroundStyle(.secondary) }
                else if session.fans.isEmpty { Text("正在读取风扇…").font(.caption) }
                ForEach(session.fans) { f in
                    HStack(spacing: 7) {
                        FanRotor(speed: f.visualTurnsPerSecond)
                        Text("风扇 \(f.id + 1)").font(.caption)
                        Spacer(minLength: 2)
                        Text(f.measuredRPM.map { "\($0) RPM" } ?? "未采集").monospacedDigit()
                        Text(Self.modeTitle(f.controlMode)).font(.caption2).foregroundStyle(.secondary)
                    }.accessibilityElement(children:.combine)
                }
                if controls {
                    HStack(spacing: 6) {
                        modeButton("自动", id: "fan.mode.auto", selected: session.allAuto && session.requestedTier == nil,
                                   enabled: session.restoringAvailable) { session.start(.restore) }
                        ForEach(FanBurst.Tier.allCases) { tier in
                            modeButton(tier.title, id: "fan.mode.\(tier.rawValue)", selected: session.verifiedTier == tier,
                                       enabled: session.canBoost(tier)) {
                                pendingTier = tier; showConfirmation = true
                            }
                        }
                    }
                    if let active = session.verifiedTier {
                        Text("\(active.title)运行中，到时交回 macOS。")
                            .font(.caption2).foregroundStyle(.secondary)
                    } else if let msg = session.message {
                        Text(msg).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else if session.systemManaged {
                        Text("系统接管中，暂不能进入手动档；风扇由 macOS 调节。")
                            .font(.caption2).foregroundStyle(.secondary)
                    } else if session.automatic {
                        Text(session.canBoost(.cooling) ? "由系统自动调节" : "由系统自动调节；降温档须有可读转速，且不会降速。")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }.task(id: visible) {
            guard !preview, visible else { return }
            while !Task.isCancelled { await session.refresh(); do { try await Task.sleep(for:.seconds(2)) } catch { break } }
        }
        .confirmationDialog("短时提速", isPresented: $showConfirmation, titleVisibility: .visible, presenting: pendingTier) { tier in
            Button("\(tier.title) \(FanBurst.seconds) 秒") { session.start(.boost(tier)) }
            Button("取消", role: .cancel) {}
        } message: { tier in
            let targets = session.fans.compactMap { fan in tier.targetRPM(for: fan).map { "风扇 \(fan.id + 1)：\($0) RPM" } }.joined(separator: "，")
            Text("目标：\(targets)。需要 macOS 管理员授权，噪声可能增大；到时交回系统。")
        }
    }

    private static func modeTitle(_ mode: PhysicalFan.ControlMode) -> String {
        switch mode {
        case .auto: return "自动"
        case .manual: return "手动"
        case .system: return "系统接管"
        case .unknown: return "未知"
        }
    }

    private func modeButton(_ title: String, id: String, selected: Bool, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 24)
                .foregroundStyle(enabled || selected ? Color.primary : Color.secondary)
                .background(selected ? DashboardTheme.amber.opacity(0.22) : Color.primary.opacity(0.07), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).disabled(!enabled)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}
