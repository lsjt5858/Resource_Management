import Foundation

/// F067 · 风扇调速与回交系统状态模型。
///
/// 只维护档位与回落逻辑，不调用风扇控制接口、不安装硬件助手：
/// - 支持自动、降温、强冷三档；
/// - 风扇缺失、不支持硬件、控制权不足或未安装助手时不适用，只能保持系统自动；
/// - 启用回落时，温度不高于阈值会自动回到系统自动档；
/// - 可随时显式交回系统自动。
public enum FanControlState {
    public enum Mode: String, CaseIterable, Equatable, Sendable {
        case systemAuto
        case cooling
        case maxCooling

        public var title: String {
            switch self {
            case .systemAuto: return "自动"
            case .cooling: return "降温"
            case .maxCooling: return "强冷"
            }
        }
    }

    public enum Availability: Equatable, Sendable {
        case available
        case noFan
        case unsupportedHardware
        case insufficientControl
        case helperNotInstalled

        public var isAvailable: Bool { self == .available }

        public var message: String {
            switch self {
            case .available: return "风扇控制可用"
            case .noFan: return "未检测到受支持的风扇，不适用。"
            case .unsupportedHardware: return "当前硬件不支持风扇控制。"
            case .insufficientControl: return "风扇控制权不足，不适用。"
            case .helperNotInstalled: return "尚未安装硬件助手，不适用。"
            }
        }
    }

    public enum RequestOutcome: Equatable, Sendable {
        case applied(Mode)
        case unchanged
        case rejected(Availability)
    }

    public struct State: Equatable, Sendable {
        public private(set) var mode: Mode = .systemAuto
        public private(set) var availability: Availability
        public mutating func updateAvailability(_ value: Availability) { availability = value }
        public var autoRestoreOnCoolDown: Bool
        public let coolDownThresholdCelsius: Double

        public init(
            availability: Availability,
            autoRestoreOnCoolDown: Bool = true,
            coolDownThresholdCelsius: Double = 60
        ) {
            self.availability = availability
            self.autoRestoreOnCoolDown = autoRestoreOnCoolDown
            self.coolDownThresholdCelsius = coolDownThresholdCelsius.isFinite ? coolDownThresholdCelsius : 60
        }

        @discardableResult
        public mutating func requestMode(_ mode: Mode) -> RequestOutcome {
            if mode == .systemAuto {
                guard self.mode != .systemAuto else { return .unchanged }
                self.mode = .systemAuto
                return .applied(.systemAuto)
            }
            guard availability.isAvailable else {
                return .rejected(availability)
            }
            guard self.mode != mode else { return .unchanged }
            self.mode = mode
            return .applied(mode)
        }

        /// 采样温度；启用回落且不低于阈值时保持当前档位，回落到阈值及以下自动交回系统。
        @discardableResult
        public mutating func sampleTemperature(_ celsius: Double) -> Bool {
            guard celsius.isFinite, mode != .systemAuto, autoRestoreOnCoolDown,
                  celsius <= coolDownThresholdCelsius else { return false }
            mode = .systemAuto
            return true
        }

        /// 显式交回系统自动档；已在自动档时返回 false。
        @discardableResult
        public mutating func returnToSystem() -> Bool {
            guard mode != .systemAuto else { return false }
            mode = .systemAuto
            return true
        }
    }

    public static let note = "只维护风扇档位与温度回落状态；需要受支持风扇与硬件助手，不调用硬件接口、不安装或移除助手。"
}
