import Foundation

/// F072 · 全局快捷键配置与冲突检测模型。
///
/// 只维护按键组合绑定，不注册系统热键、不监听键盘事件：
/// - 支持主窗口、菜单栏面板、常亮、清洁屏幕、风扇降温、隐藏桌面与外接显示器；
/// - 按键组合必须包含 ⌃/⌥/⌘ 中至少一个修饰键（仅 Shift 不允许），键名规范为大写字母/数字、
///   F1–F20 或固定特殊键；
/// - 支持清除单键、重置单项/全部到调用方提供的默认值、检测相同组合冲突并保留指定动作。
public enum GlobalShortcutAction: String, CaseIterable, Equatable, Sendable, Identifiable {
    case mainWindow
    case menuPanel
    case keepAwake
    case cleanScreen
    case fanCooling
    case hideDesktop
    case externalDisplay

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .mainWindow: return "主窗口"
        case .menuPanel: return "菜单栏面板"
        case .keepAwake: return "保持常亮"
        case .cleanScreen: return "清洁屏幕"
        case .fanCooling: return "风扇降温"
        case .hideDesktop: return "隐藏桌面"
        case .externalDisplay: return "外接显示器"
        }
    }
}

public struct GlobalShortcut: Equatable, Hashable, Sendable {
    public enum Modifier: String, CaseIterable, Hashable, Sendable {
        case control
        case option
        case shift
        case command

        public var symbol: String {
            switch self {
            case .control: return "⌃"
            case .option: return "⌥"
            case .shift: return "⇧"
            case .command: return "⌘"
            }
        }
    }

    public let modifiers: Set<Modifier>
    public let key: String

    public init?(modifiers: Set<Modifier>, key: String) {
        guard modifiers.contains(.control) || modifiers.contains(.option) || modifiers.contains(.command),
              let normalized = Self.normalizeKey(key) else { return nil }
        self.modifiers = modifiers
        self.key = normalized
    }

    public var display: String {
        let order: [Modifier] = [.control, .option, .shift, .command]
        return order.filter(modifiers.contains).map(\.symbol).joined() + key
    }

    static func normalizeKey(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let upper = trimmed.uppercased()
        if upper.utf8.count == 1,
           let scalar = upper.unicodeScalars.first,
           (0x41...0x5A).contains(scalar.value) || (0x30...0x39).contains(scalar.value) {
            return upper
        }
        if upper.hasPrefix("F"), let number = Int(upper.dropFirst()), (1...20).contains(number) {
            return "F\(number)"
        }
        let specials: [String: String] = [
            "SPACE": "Space",
            "RETURN": "Return",
            "ESCAPE": "Escape",
            "TAB": "Tab",
            "DELETE": "Delete",
            "BACKSPACE": "Backspace",
            "LEFT": "Left",
            "RIGHT": "Right",
            "UP": "Up",
            "DOWN": "Down"
        ]
        return specials[upper]
    }
}

public struct ShortcutConfiguration: Equatable, Sendable {
    public let defaults: [GlobalShortcutAction: GlobalShortcut]
    public private(set) var bindings: [GlobalShortcutAction: GlobalShortcut]

    public init(
        defaults: [GlobalShortcutAction: GlobalShortcut] = [:],
        bindings: [GlobalShortcutAction: GlobalShortcut]? = nil
    ) {
        self.defaults = defaults
        self.bindings = bindings ?? defaults
    }

    public func binding(for action: GlobalShortcutAction) -> GlobalShortcut? {
        bindings[action]
    }

    public mutating func set(_ shortcut: GlobalShortcut?, for action: GlobalShortcutAction) {
        if let shortcut {
            bindings[action] = shortcut
        } else {
            bindings.removeValue(forKey: action)
        }
    }

    public mutating func clear(_ action: GlobalShortcutAction) {
        bindings.removeValue(forKey: action)
    }

    public mutating func reset(_ action: GlobalShortcutAction) {
        if let shortcut = defaults[action] {
            bindings[action] = shortcut
        } else {
            bindings.removeValue(forKey: action)
        }
    }

    public mutating func resetAll() {
        bindings = defaults
    }

    /// 所有冲突组合，动作按 `GlobalShortcutAction.allCases` 固定顺序排列。
    public var conflicts: [GlobalShortcut: [GlobalShortcutAction]] {
        var grouped: [GlobalShortcut: [GlobalShortcutAction]] = [:]
        for action in GlobalShortcutAction.allCases {
            guard let shortcut = bindings[action] else { continue }
            grouped[shortcut, default: []].append(action)
        }
        return grouped.filter { $0.value.count > 1 }
    }

    public var hasConflicts: Bool { !conflicts.isEmpty }

    public func conflictingActions(for action: GlobalShortcutAction) -> [GlobalShortcutAction] {
        guard let shortcut = bindings[action], let actions = conflicts[shortcut] else { return [] }
        return actions.filter { $0 != action }
    }

    /// 冲突处理：保留指定动作的组合，清除其他占用相同组合的动作，返回被清除的动作。
    @discardableResult
    public mutating func resolveConflict(for shortcut: GlobalShortcut, keeping action: GlobalShortcutAction) -> [GlobalShortcutAction] {
        guard bindings[action] == shortcut else { return [] }
        var cleared: [GlobalShortcutAction] = []
        for other in GlobalShortcutAction.allCases where other != action && bindings[other] == shortcut {
            bindings.removeValue(forKey: other)
            cleared.append(other)
        }
        return cleared
    }
}

public enum GlobalShortcutCatalog {
    public static let note = "只维护全局快捷键绑定与冲突检测，不注册系统热键、不监听键盘事件，也不能绕过系统权限要求。"
}
