import Foundation
import IOKit.pwr_mgt
import IOKit.ps
import ResourceCore

enum KeepAwakeAssertionKind: String, Equatable, Sendable {
    case preventIdleDisplaySleep
    case preventIdleSystemSleep
}

@MainActor
protocol KeepAwakePowerBackend: AnyObject {
    func createAssertion(kind: KeepAwakeAssertionKind, reason: String) -> UInt32?
    func releaseAssertion(_ token: UInt32)
    func batteryPercent() -> Int?
    func isThermalCritical() -> Bool
}

/// F059 · 保持常亮的真实电源控制：用 IOKit 电源断言阻止空闲息屏/系统空闲睡眠。
/// 只影响空闲睡眠；合盖防睡眠需要管理员权限，未在本次接入。
@MainActor
final class KeepAwakeController: ObservableObject {
    static let shared = KeepAwakeController()

    @Published private(set) var state: KeepAwakeSession.State
    @Published private(set) var lastError: String?

    private let backend: KeepAwakePowerBackend
    private let autoTicking: Bool
    private var displayToken: UInt32?
    private var systemToken: UInt32?
    private var tickTask: Task<Void, Never>?

    init(
        backend: KeepAwakePowerBackend = IOKitKeepAwakeBackend(),
        autoTicking: Bool = true
    ) {
        self.backend = backend
        self.autoTicking = autoTicking
        state = KeepAwakeSession.State()
    }

    @discardableResult
    func start(
        target: KeepAwakeSession.Target,
        duration: KeepAwakeSession.Duration,
        now: Date = Date()
    ) -> Bool {
        guard state.start(target: target, duration: duration, now: now) else {
            return false
        }
        guard acquireAssertions(for: target) else {
            state.stop()
            releaseAssertions()
            lastError = "无法创建电源保持断言，本次保持常亮未启动。"
            return false
        }
        lastError = nil
        if autoTicking { startTicking() }
        return true
    }

    func stop() {
        tickTask?.cancel()
        tickTask = nil
        state.stop()
        releaseAssertions()
        lastError = nil
    }

    func setShowsCoffeeIcon(_ shows: Bool) {
        state.showsCoffeeIcon = shows
    }

    /// 推进定时、电量与过热保护；由实时计时任务或测试显式调用。
    func tick(now: Date = Date(), limits: KeepAwakeSession.Limits = KeepAwakeSession.Limits()) {
        let result = state.tick(
            now: now,
            batteryPercent: backend.batteryPercent(),
            lidOverheated: backend.isThermalCritical(),
            limits: limits
        )
        switch result {
        case .unchanged:
            break
        case .paused:
            releaseAssertions()
        case .resumed:
            guard let target = state.target else { return }
            if !acquireAssertions(for: target) {
                tickTask?.cancel()
                tickTask = nil
                state.stop()
                releaseAssertions()
                lastError = "恢复保持常亮时无法创建电源保持断言。"
            }
        case .expired:
            tickTask?.cancel()
            tickTask = nil
            releaseAssertions()
        }
    }

    private func acquireAssertions(for target: KeepAwakeSession.Target) -> Bool {
        releaseAssertions()
        let needsDisplay = target == .screen || target == .both
        let needsSystem = target == .task || target == .both
        if needsDisplay {
            guard let token = backend.createAssertion(
                kind: .preventIdleDisplaySleep,
                reason: "资源管理：保持屏幕常亮"
            ) else { return false }
            displayToken = token
        }
        if needsSystem {
            guard let token = backend.createAssertion(
                kind: .preventIdleSystemSleep,
                reason: "资源管理：保持任务运行"
            ) else { return false }
            systemToken = token
        }
        return true
    }

    private func releaseAssertions() {
        if let token = displayToken {
            backend.releaseAssertion(token)
            displayToken = nil
        }
        if let token = systemToken {
            backend.releaseAssertion(token)
            systemToken = nil
        }
    }

    private func startTicking() {
        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self else { return }
                self.tick()
            }
        }
    }
}

@MainActor
final class IOKitKeepAwakeBackend: KeepAwakePowerBackend {
    func createAssertion(kind: KeepAwakeAssertionKind, reason: String) -> UInt32? {
        var assertionID: IOPMAssertionID = 0
        let type: CFString
        switch kind {
        case .preventIdleDisplaySleep:
            type = kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString
        case .preventIdleSystemSleep:
            type = kIOPMAssertionTypePreventUserIdleSystemSleep as CFString
        }
        let result = IOPMAssertionCreateWithName(
            type,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString,
            &assertionID
        )
        return result == kIOReturnSuccess ? UInt32(assertionID) : nil
    }

    func releaseAssertion(_ token: UInt32) {
        IOPMAssertionRelease(IOPMAssertionID(token))
    }

    func batteryPercent() -> Int? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return nil
        }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(snapshot, source)?
                .takeUnretainedValue() as? [String: Any],
                let type = description[kIOPSTypeKey] as? String,
                type == (kIOPSInternalBatteryType as String),
                let current = description[kIOPSCurrentCapacityKey] as? Int,
                let maximum = description[kIOPSMaxCapacityKey] as? Int,
                maximum > 0 else { continue }
            return Int((Double(current) / Double(maximum) * 100).rounded())
        }
        return nil
    }

    func isThermalCritical() -> Bool {
        ProcessInfo.processInfo.thermalState == .critical
    }
}
