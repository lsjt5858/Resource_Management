import Foundation

/// F060 · 清洁屏幕与锁键会话状态模型。
///
/// 只维护擦拭会话的计时、退出与特殊键拦截状态，不真正覆盖屏幕或修改系统设置：
/// - 支持定时自动退出与手动退出；定时秒数必须为正；
/// - 只有会话进行中且辅助功能权限已授予时才拦截亮度等特殊键；
/// - 权限状态可独立更新；退出会话立即停止拦截；
/// - 该功能不等于垃圾清理，不触碰个人文件。
public enum CleanScreenSession {
    public enum Permission: String, CaseIterable, Equatable, Sendable {
        case unknown
        case granted
        case denied

        public var title: String {
            switch self {
            case .unknown: return "未确认"
            case .granted: return "已授予辅助功能权限"
            case .denied: return "未授予辅助功能权限"
            }
        }
    }

    public enum ExitReason: Equatable, Sendable {
        case manual
        case timer
    }

    public struct State: Equatable, Sendable {
        public private(set) var isActive: Bool = false
        public private(set) var startedAt: Date?
        public private(set) var endsAt: Date?
        public private(set) var permission: Permission

        public init(permission: Permission = .unknown) {
            self.permission = permission
        }

        public var blocksSpecialKeys: Bool {
            isActive && permission == .granted
        }

        public mutating func setPermission(_ permission: Permission) {
            self.permission = permission
        }

        /// 开始擦拭会话；已活动或定时秒数非正时拒绝。`durationSeconds == nil` 表示仅手动退出。
        @discardableResult
        public mutating func start(
            durationSeconds: Int? = nil,
            now: Date,
            permission: Permission? = nil
        ) -> Bool {
            guard !isActive else { return false }
            let end: Date?
            if let durationSeconds {
                guard durationSeconds > 0 else { return false }
                end = now.addingTimeInterval(TimeInterval(durationSeconds))
            } else {
                end = nil
            }
            if let permission { self.permission = permission }
            isActive = true
            startedAt = now
            endsAt = end
            return true
        }

        /// 定时到达时自动结束并返回 `.timer`。
        @discardableResult
        public mutating func tick(now: Date) -> ExitReason? {
            guard isActive, let endsAt, now >= endsAt else { return nil }
            clear()
            return .timer
        }

        @discardableResult
        public mutating func exitManually() -> ExitReason? {
            guard isActive else { return nil }
            clear()
            return .manual
        }

        private mutating func clear() {
            isActive = false
            startedAt = nil
            endsAt = nil
        }
    }

    public static let note = "只维护清洁屏幕会话：黑屏擦拭、定时或手动退出，并在已获辅助功能权限时拦截亮度等特殊键；不等同于垃圾清理，不修改系统设置。"
}
