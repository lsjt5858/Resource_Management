import SwiftUI
import ResourceCore

@MainActor final class PhysicalFanSession: ObservableObject {
    static let shared = PhysicalFanSession()
    @Published private(set) var fans: [PhysicalFan] = []
    @Published private(set) var readIssue: String?
    @Published private(set) var message: String?
    @Published private(set) var activeTier: FanBurst.Tier?
    @Published private(set) var busy = false
    @Published private(set) var restoring = false
    private var engine: URL?
    private var channel: PersistentFanChannel?
    private var inFlight = false
    private var refreshGeneration = 0
    func refresh(force: Bool = false) async {
        guard force || !inFlight else { return }
        inFlight = true
        refreshGeneration += 1
        let generation = refreshGeneration
        defer { if generation == refreshGeneration { inFlight = false } }
        do {
            if engine == nil {
                guard let candidate = FanBurst.locate(), try await Task.detached(operation: { try PhysicalFanEngine.verified(candidate) }).value else { throw FanBurst.Failure.unavailable }
                engine = candidate
            }
            guard let engine else { throw FanBurst.Failure.unavailable }
            let values = try await PhysicalFanEngine.sample(engine)
            guard generation == refreshGeneration else { return }
            try Task.checkCancellation(); fans = values; readIssue = values.isEmpty ? "未检测到可读风扇。" : nil
        } catch is CancellationError { }
        catch { if generation == refreshGeneration { fans = []; readIssue = "无法读取风扇；请核对 Apple Silicon 机型与随包风扇组件。" } }
    }
    var automatic: Bool { !fans.isEmpty && fans.allSatisfy { $0.controlMode == .auto || $0.controlMode == .system } }
    var allAuto: Bool { !fans.isEmpty && fans.allSatisfy { $0.controlMode == .auto } }
    var systemManaged: Bool { fans.contains { $0.controlMode == .system } }
    var verifiedTier: FanBurst.Tier? {
        guard let activeTier, activeTier.matchesReadback(fans) else { return nil }
        return activeTier
    }
    var restoringAvailable: Bool {
        FanBurst.canReturnToAuto(fans: fans, busy: busy || restoring, needsRestoreCheck: needsRestoreCheck)
    }
    func canBoost(_ tier: FanBurst.Tier) -> Bool {
        guard readIssue == nil, !restoring else { return false }
        return FanBurst.selectable(tier, fans: fans, activeTier: verifiedTier, busy: busy)
    }
    /// 用户显式点按档位时不再因非权限预检静默失效；实际写入与回读由 root broker
    /// 再核验，失败会回到界面显示明确原因。
    func canStartBoost(_ tier: FanBurst.Tier) -> Bool {
        guard readIssue == nil, !busy, !restoring, !fans.isEmpty, verifiedTier != tier else { return false }
        return true
    }
    private var needsRestoreCheck = false
    func start(_ request: FanBurst.Request) {
        guard let engine, !busy, !restoring else { return }
        switch request {
        case .boost(let tier): guard canStartBoost(tier) else { return }; busy = true
        case .restore: guard restoringAvailable else { return }; restoring = true; busy = true
        }
        message = channel == nil
            ? "首次切换需要管理员授权；本次运行内后续切换无需再次输入。"
            : "正在切换风扇档位；以硬件回读为准。"
        Task {
            var failure: FanBurst.Failure?
            do {
                if channel == nil {
                    let newChannel = PersistentFanChannel(engine: engine)
                    channel = newChannel
                }
                guard let channel else { throw FanBurst.Failure.unavailable }
                try await channel.apply(request)
                needsRestoreCheck = false
                switch request {
                case .boost(let tier):
                    activeTier = tier
                    message = "已切换到\(tier.title)档；将保持运行，点「自动」停止并交回 macOS。"
                case .restore:
                    activeTier = nil
                    message = "已交回 macOS 自动调节；本次运行内仍可直接切换降温或强冷。"
                }
            } catch {
                let caught = error as? FanBurst.Failure ?? .unconfirmed
                failure = caught
                switch caught {
                case .interrupted, .restoreNotConfirmed, .unconfirmed:
                    needsRestoreCheck = true
                case .writeFailed, .modeNotConfirmed, .targetNotConfirmed, .authorizationCancelled, .authorizationFailed, .busy, .refused, .staging:
                    needsRestoreCheck = false
                default: break
                }
                if [.writeFailed, .modeNotConfirmed, .targetNotConfirmed].contains(caught) { activeTier = nil }
                message = caught.detail
            }
            if channel?.isAlive != true {
                channel?.discardIfDead()
                channel = nil
            }
            await refresh(force: true)
            switch request {
            case .boost(let tier):
                if failure == nil {
                    if tier.matchesReadback(fans) { activeTier = tier }
                    else {
                        activeTier = nil
                        message = "未回读到\(tier.title)目标档位，请检查实时档位后重试。"
                    }
                }
            case .restore:
                if failure == nil && !allAuto && !systemManaged {
                    needsRestoreCheck = true
                    message = FanBurst.Failure.restoreNotConfirmed.detail
                } else if failure == nil {
                    activeTier = nil
                }
            }
            busy = false
            restoring = false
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
                        modeButton("自动", id: "fan.mode.auto", selected: session.allAuto && session.verifiedTier == nil,
                                   enabled: session.restoringAvailable) { session.start(.restore) }
                        ForEach(FanBurst.Tier.allCases) { tier in
                            modeButton(tier.title, id: "fan.mode.\(tier.rawValue)", selected: session.verifiedTier == tier,
                                       enabled: session.canStartBoost(tier)) {
                                session.start(.boost(tier))
                            }
                        }
                    }
                    if session.busy {
                        Text(session.message ?? "等待系统授权；以硬件回读为准。")
                            .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else if let active = session.verifiedTier {
                        Text("\(active.title)运行中，持续保持；点「自动」停止并交回 macOS。")
                            .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else if let msg = session.message {
                        Text(msg).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else if session.systemManaged {
                        Text("当前由 macOS 系统管理；仍可选择降温或强冷手动接管，首次需输入一次管理员密码。")
                            .font(.caption2).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if session.automatic {
                        Text(session.canBoost(.cooling) ? "由系统自动调节；首次切换需输入一次管理员密码。" : "由系统自动调节；降温档须有可读转速，且不会降速。")
                            .font(.caption2).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }.task(id: visible) {
            guard !preview, visible else { return }
            while !Task.isCancelled { await session.refresh(); do { try await Task.sleep(for:.seconds(2)) } catch { break } }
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
