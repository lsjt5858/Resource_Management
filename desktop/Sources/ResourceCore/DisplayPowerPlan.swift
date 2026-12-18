import Foundation

/// F064 · 外接或内建屏幕开关只读状态模型。
///
/// 只维护显示器开关计划，不调用系统显示器 API、不断开供电：
/// - 支持内建与外接屏幕分别关闭或重新开启；
/// - 任意关闭操作必须至少保留一个开启的屏幕；
/// - 关闭或开启不会移除显示器记录，重新开启后恢复可用。
public enum DisplayPowerPlan {
    public enum Kind: String, CaseIterable, Equatable, Sendable {
        case builtIn
        case external

        public var title: String {
            switch self {
            case .builtIn: return "内建屏幕"
            case .external: return "外接屏幕"
            }
        }
    }

    public struct Display: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let kind: Kind
        public var isOn: Bool

        public init(id: String, name: String, kind: Kind, isOn: Bool) {
            self.id = id
            self.name = name
            self.kind = kind
            self.isOn = isOn
        }
    }

    public enum Issue: Equatable, Sendable {
        case unknownDisplay(String)
        case cannotTurnOffLastDisplay

        public var message: String {
            switch self {
            case .unknownDisplay(let id): return "未找到显示器：\(id)"
            case .cannotTurnOffLastDisplay: return "至少需要保留一个开启的屏幕。"
            }
        }
    }

    public enum Outcome: Equatable, Sendable {
        case changed(displayID: String, isOn: Bool)
        case unchanged
        case rejected(Issue)
    }

    public struct State: Equatable, Sendable {
        public private(set) var displays: [Display]

        public init(displays: [Display]) {
            self.displays = displays
        }

        public var onDisplays: [Display] {
            displays.filter(\.isOn)
        }

        public func canTurnOff(_ displayID: String) -> Bool {
            guard let display = displays.first(where: { $0.id == displayID }) else { return false }
            return display.isOn && onDisplays.count > 1
        }

        @discardableResult
        public mutating func turnOff(_ displayID: String) -> Outcome {
            guard let index = displays.firstIndex(where: { $0.id == displayID }) else {
                return .rejected(.unknownDisplay(displayID))
            }
            guard displays[index].isOn else {
                return .unchanged
            }
            guard onDisplays.count > 1 else {
                return .rejected(.cannotTurnOffLastDisplay)
            }
            displays[index].isOn = false
            return .changed(displayID: displayID, isOn: false)
        }

        @discardableResult
        public mutating func turnOn(_ displayID: String) -> Outcome {
            guard let index = displays.firstIndex(where: { $0.id == displayID }) else {
                return .rejected(.unknownDisplay(displayID))
            }
            guard !displays[index].isOn else {
                return .unchanged
            }
            displays[index].isOn = true
            return .changed(displayID: displayID, isOn: true)
        }
    }

    public static let note = "只维护显示器开关状态：关闭或重新开启时不断开供电，至少保留一个开启的屏幕；不调用系统显示器 API。"
}
