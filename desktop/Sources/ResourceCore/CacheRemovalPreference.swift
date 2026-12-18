import Foundation

/// F005 · 清理页缓存删除去向偏好。
///
/// 该偏好只用于清理页缓存目标：选择移到废纸篓或永久删除。
/// 卸载内容仍走废纸篓，不能据此推断其他模块使用相同路径。
/// 本版只保存偏好并展示范围说明，尚未接入清理页的实际删除执行。
public enum CacheRemovalDestination: String, CaseIterable, Equatable, Sendable {
    case trash
    case permanent

    public var title: String {
        switch self {
        case .trash: return "移到废纸篓"
        case .permanent: return "永久删除"
        }
    }
}

public enum CacheRemovalPreference {
    public static let preferenceKey = "cacheRemovalDestination"
    public static let defaultDestination: CacheRemovalDestination = .trash
    public static let scopeNote = "仅影响清理页缓存；卸载内容仍移到废纸篓，不能推断其他模块走同样路径。"

    /// 解析持久化值；未知、空值或缺失一律回退到默认的废纸篓。
    public static func destination(from rawValue: String?) -> CacheRemovalDestination {
        guard let rawValue, let value = CacheRemovalDestination(rawValue: rawValue) else {
            return defaultDestination
        }
        return value
    }

    public static func current(in defaults: UserDefaults = .standard) -> CacheRemovalDestination {
        destination(from: defaults.string(forKey: preferenceKey))
    }

    public static func set(_ destination: CacheRemovalDestination, in defaults: UserDefaults = .standard) {
        defaults.set(destination.rawValue, forKey: preferenceKey)
    }
}
