import Combine
import Foundation
import ResourceCore

/// F034 忽略规则的专用持久化封装。
///
/// - 键名独立于其他功能的偏好命名空间；`UserDefaults` 可注入，测试使用隔离 suite。
/// - 每次写入前先从同一 app scope 重读已持久化规则再合并，多窗口/多实例不会
///   用各自缓存覆盖彼此；读取到损坏或旧版本数据时拒写，保留原字节不被空集覆盖。
/// - 预览模式与未查询状态不读写本封装；这里只做规则的存取，不发起查询、更新或通知。
@MainActor
final class AppStoreUpdateIgnorePreferences: ObservableObject {
    static let key = "appStoreUpdateIgnoredVersions"
    private let defaults: UserDefaults

    @Published private(set) var rules: AppStoreUpdateIgnoreSet
    private(set) var revision = UUID()

    enum SaveError: LocalizedError {
        case unavailable
        case failed

        var errorDescription: String? {
            switch self {
            case .unavailable: "无法读取已保存的忽略规则，原数据已保留。"
            case .failed: "未能保存忽略规则，本次更改未应用。"
            }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // 损坏数据回空镜像：绝不据此忽略任何版本；但不覆写原字节（写入路径会拒写）。
        rules = Self.load(from: defaults) ?? AppStoreUpdateIgnoreSet()
    }

    /// 从持久化层重读并刷新本副本；损坏数据返回 nil，不更新已发布规则。
    @discardableResult
    func reload() -> AppStoreUpdateIgnoreSet? {
        guard let stored = Self.load(from: defaults) else { return nil }
        rules = stored
        revision = UUID()
        return stored
    }

    func add(_ rule: AppStoreUpdateIgnoreRule) throws {
        guard let persisted = Self.load(from: defaults) else { throw SaveError.unavailable }
        var next = persisted
        next.add(rule)
        guard next != persisted else { return }
        try Self.persist(next, defaults: defaults)
        rules = next
        revision = UUID()
    }

    func remove(_ rule: AppStoreUpdateIgnoreRule) throws {
        guard let persisted = Self.load(from: defaults) else { throw SaveError.unavailable }
        var next = persisted
        next.remove(rule)
        guard next != persisted else { return }
        try Self.persist(next, defaults: defaults)
        rules = next
        revision = UUID()
    }

    private static func persist(_ set: AppStoreUpdateIgnoreSet, defaults: UserDefaults) throws {
        guard let data = try? JSONEncoder().encode(set) else { throw SaveError.failed }
        defaults.set(data, forKey: key)
        guard defaults.data(forKey: key) == data else { throw SaveError.failed }
    }

    /// 返回 nil 表示键存在但内容损坏、类型不符或版本不支持；缺键返回空集。
    private static func load(from defaults: UserDefaults) -> AppStoreUpdateIgnoreSet? {
        guard let value = defaults.object(forKey: Self.key) else { return AppStoreUpdateIgnoreSet() }
        // 类型不符（如字符串/数字/数组）按损坏处理：拒写，原字节保留。
        guard let data = value as? Data else { return nil }
        return try? JSONDecoder().decode(AppStoreUpdateIgnoreSet.self, from: data)
    }
}
