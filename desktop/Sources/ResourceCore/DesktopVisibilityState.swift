import Foundation

/// F062 · 隐藏桌面图标和小组件状态模型。
///
/// 只维护临时隐藏与恢复状态，不删除文件、不修改访达或系统桌面设置：
/// - 隐藏前记录原有图标与小组件可见性；
/// - 隐藏时同时隐藏图标和小组件，重复隐藏不改写原始记录；
/// - 恢复时回到隐藏前记录的状态，尊重原有小组件设置。
public enum DesktopVisibilityState {
    public struct Snapshot: Equatable, Sendable {
        public var iconsHidden: Bool
        public var widgetsHidden: Bool

        public init(iconsHidden: Bool = false, widgetsHidden: Bool = false) {
            self.iconsHidden = iconsHidden
            self.widgetsHidden = widgetsHidden
        }
    }

    public struct State: Equatable, Sendable {
        public private(set) var original: Snapshot
        public private(set) var current: Snapshot

        public init(original: Snapshot = Snapshot()) {
            self.original = original
            current = original
        }

        public var isHidden: Bool {
            current.iconsHidden && current.widgetsHidden
        }

        /// 临时隐藏桌面图标与小组件；状态未变化时返回 false，不覆盖原记录。
        @discardableResult
        public mutating func hide() -> Bool {
            guard !isHidden else { return false }
            current = Snapshot(iconsHidden: true, widgetsHidden: true)
            return true
        }

        /// 恢复到隐藏前记录的状态；当前已与原始状态一致时返回 false。
        @discardableResult
        public mutating func restore() -> Bool {
            guard current != original else { return false }
            current = original
            return true
        }
    }

    public static let note = "只维护桌面图标与小组件的隐藏/恢复状态：隐藏不删除文件，恢复时回到隐藏前记录的小组件设置；不修改访达或系统桌面设置。"
}
