import Foundation

/// F059 · 保持常亮与合盖任务会话状态模型。
///
/// 只维护会话状态，不修改系统电源设置、不阻止合盖睡眠：
/// - 支持保持屏幕、保持任务或两者，定时或持续保持；
/// - 低电量达到阈值或合盖过热时暂停，条件恢复后继续；
/// - 可按设置显示咖啡杯指示；暂停期间仍属于活动会话，但不再处于运行态；
/// - 定时结束自动停止并清理状态。
public enum KeepAwakeSession {
    public enum Target: String, CaseIterable, Equatable, Sendable {
        case screen
        case task
        case both

        public var title: String {
            switch self {
            case .screen: return "保持屏幕"
            case .task: return "保持任务"
            case .both: return "屏幕与任务"
            }
        }
    }

    public enum Duration: Equatable, Sendable {
        case continuous
        case timed(minutes: Int)
    }

    public enum PauseReason: Equatable, Sendable {
        case lowBattery(percent: Int)
        case lidOverheat

        public var message: String {
            switch self {
            case .lowBattery(let percent): return "电量低（\(percent)%），已暂停保持常亮。"
            case .lidOverheat: return "合盖过热，已暂停保持常亮。"
            }
        }
    }

    public struct Limits: Equatable, Sendable {
        public let lowBatteryThresholdPercent: Int

        public init(lowBatteryThresholdPercent: Int = 20) {
            self.lowBatteryThresholdPercent = min(max(lowBatteryThresholdPercent, 1), 100)
        }
    }

    public enum TickResult: Equatable, Sendable {
        case unchanged
        case paused(PauseReason)
        case resumed
        case expired
    }

    public struct State: Equatable, Sendable {
        public private(set) var isActive: Bool = false
        public private(set) var target: Target?
        public private(set) var startedAt: Date?
        public private(set) var endsAt: Date?
        public private(set) var pausedReason: PauseReason?
        public var showsCoffeeIcon: Bool

        public init(showsCoffeeIcon: Bool = true) {
            self.showsCoffeeIcon = showsCoffeeIcon
        }

        public var isPaused: Bool { pausedReason != nil }
        public var isRunning: Bool { isActive && pausedReason == nil }
        public var isCoffeeIconVisible: Bool { isActive && showsCoffeeIcon }

        /// 启动新会话；已处于活动会话或定时分钟数非正时拒绝。
        @discardableResult
        public mutating func start(target: Target, duration: Duration, now: Date) -> Bool {
            guard !isActive else { return false }
            let end: Date?
            switch duration {
            case .continuous:
                end = nil
            case .timed(let minutes):
                guard minutes > 0 else { return false }
                end = now.addingTimeInterval(TimeInterval(minutes * 60))
            }
            isActive = true
            self.target = target
            startedAt = now
            endsAt = end
            pausedReason = nil
            return true
        }

        public mutating func stop() {
            isActive = false
            target = nil
            startedAt = nil
            endsAt = nil
            pausedReason = nil
        }

        /// 按当前时间与条件推进会话：先检查定时结束，再检查暂停/恢复条件。
        @discardableResult
        public mutating func tick(
            now: Date,
            batteryPercent: Int?,
            lidOverheated: Bool,
            limits: Limits = Limits()
        ) -> TickResult {
            guard isActive else { return .unchanged }
            if let endsAt, now >= endsAt {
                stop()
                return .expired
            }
            let hazard: PauseReason?
            if let batteryPercent, batteryPercent <= limits.lowBatteryThresholdPercent {
                hazard = .lowBattery(percent: batteryPercent)
            } else if lidOverheated {
                hazard = .lidOverheat
            } else {
                hazard = nil
            }

            if let hazard {
                if pausedReason == hazard { return .unchanged }
                pausedReason = hazard
                return .paused(hazard)
            }
            if pausedReason != nil {
                pausedReason = nil
                return .resumed
            }
            return .unchanged
        }
    }

    public static let note = "只维护常亮会话状态：定时或持续保持屏幕/任务，低电量或合盖过热时暂停并在条件恢复后继续，可显示咖啡杯指示；不修改系统电源设置、不阻止合盖睡眠。"
}
