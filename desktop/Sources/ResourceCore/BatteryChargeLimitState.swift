import Foundation

/// F068 · 电池充电上限与临时充满状态模型。
///
/// 只维护充电策略状态，不修改系统充电或硬件寄存器：
/// - 支持的设备可在约 80% 上限暂停充电（上限钳制 50–95%，默认 80）；
/// - 临时充满仅在充电上限已启用时允许，充满后恢复到上限模式；
/// - 无内置电池、硬件不支持、控制权不足或未安装助手时不适用，拒绝启用。
public enum BatteryChargeLimitState {
    public enum Availability: Equatable, Sendable {
        case available
        case noBattery
        case unsupportedHardware
        case helperNotInstalled
        case insufficientControl

        public var isApplicable: Bool { self == .available }

        public var message: String {
            switch self {
            case .available: return "电池充电控制可用"
            case .noBattery: return "没有内置电池，不适用。"
            case .unsupportedHardware: return "当前硬件不支持充电上限控制。"
            case .helperNotInstalled: return "尚未安装硬件助手，不适用。"
            case .insufficientControl: return "充电控制接口不可用。"
            }
        }
    }

    public enum Mode: String, CaseIterable, Equatable, Sendable {
        case systemDefault
        case limitEnabled
        case temporaryFullCharge

        public var title: String {
            switch self {
            case .systemDefault: return "系统默认"
            case .limitEnabled: return "限制充电"
            case .temporaryFullCharge: return "临时充满"
            }
        }
    }

    public enum Rejection: Equatable, Sendable {
        case availability(Availability)
        case limitNotEnabled

        public var message: String {
            switch self {
            case .availability(let availability): return availability.message
            case .limitNotEnabled: return "需先启用充电上限，才能开始临时充满。"
            }
        }
    }

    public enum Outcome: Equatable, Sendable {
        case applied(Mode)
        case unchanged
        case rejected(Rejection)
    }

    public struct State: Equatable, Sendable {
        public private(set) var mode: Mode = .systemDefault
        public let availability: Availability
        public let limitPercent: Int

        public init(availability: Availability, limitPercent: Int = 80) {
            self.availability = availability
            self.limitPercent = min(max(limitPercent, 50), 95)
        }

        public var isApplicable: Bool { availability.isApplicable }
        public var isLimiting: Bool { mode == .limitEnabled || mode == .temporaryFullCharge }

        /// 启用约 80% 充电上限。
        @discardableResult
        public mutating func enableLimit() -> Outcome {
            guard availability.isApplicable else {
                return .rejected(.availability(availability))
            }
            guard !isLimiting else { return .unchanged }
            mode = .limitEnabled
            return .applied(.limitEnabled)
        }

        /// 在限制充电生效时临时充满至 100%。
        @discardableResult
        public mutating func startTemporaryFullCharge() -> Outcome {
            guard availability.isApplicable else {
                return .rejected(.availability(availability))
            }
            guard mode != .temporaryFullCharge else { return .unchanged }
            guard mode == .limitEnabled else {
                return .rejected(.limitNotEnabled)
            }
            mode = .temporaryFullCharge
            return .applied(.temporaryFullCharge)
        }

        /// 临时充满完成后回到限制充电；不在临时充满状态时返回 unchanged。
        @discardableResult
        public mutating func completeTemporaryFullCharge() -> Outcome {
            guard mode == .temporaryFullCharge else { return .unchanged }
            mode = .limitEnabled
            return .applied(.limitEnabled)
        }

        /// 恢复系统默认充电策略。
        @discardableResult
        public mutating func restoreSystemDefault() -> Bool {
            guard mode != .systemDefault else { return false }
            mode = .systemDefault
            return true
        }
    }

    public static let note = "只维护电池充电上限与临时充满状态；无内置电池或控制接口不可用时不适用，不修改系统充电设置或硬件。"
}
