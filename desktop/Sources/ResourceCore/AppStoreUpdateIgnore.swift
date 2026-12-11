import Foundation

/// F034 · 对「已确认有更高版本」的条目，按 同 Bundle ID + 同渠道 + 精确远端版本
/// 忽略该版本的更新提醒。
///
/// - 规则只压制提醒，不授权访问、下载、安装或升级；也不做后台查询或通知。
/// - 版本必须精确相等：旧规则不会吞掉另一个（更高或不同）版本的提醒。
/// - 规则可在页面撤销；不新增独立设置页。
public enum AppStoreIgnoreChannel: String, Codable, Sendable {
    /// 中国区 Mac App Store（本功能唯一渠道）。
    case macAppStoreCN
}

/// 一条忽略规则：身份三元组精确匹配。
public struct AppStoreUpdateIgnoreRule: Equatable, Hashable, Codable, Sendable {
    public let bundleID: String
    public let channel: AppStoreIgnoreChannel
    public let remoteVersion: String

    public init?(bundleID: String, channel: AppStoreIgnoreChannel, remoteVersion: String) {
        let id = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let version = remoteVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !version.isEmpty else { return nil }
        self.bundleID = id
        self.channel = channel
        self.remoteVersion = version
    }
}

/// 忽略规则集合。纯值类型，持久化由专用封装负责；编解码拒绝未知字段与旧 schema。
public struct AppStoreUpdateIgnoreSet: Equatable, Codable, Sendable {
    public private(set) var rules: [AppStoreUpdateIgnoreRule]

    public init(rules: [AppStoreUpdateIgnoreRule] = []) {
        self.rules = Self.deduplicated(rules)
    }

    public mutating func add(_ rule: AppStoreUpdateIgnoreRule) {
        guard !rules.contains(rule) else { return }
        rules.append(rule)
    }

    public mutating func remove(_ rule: AppStoreUpdateIgnoreRule) {
        rules.removeAll { $0 == rule }
    }

    /// 精确三元组匹配；版本不同不命中，旧规则不会吞掉新的更高版本。
    public func rule(
        bundleID: String,
        remoteVersion: String,
        channel: AppStoreIgnoreChannel
    ) -> AppStoreUpdateIgnoreRule? {
        rules.first {
            $0.bundleID == bundleID
                && $0.remoteVersion == remoteVersion
                && $0.channel == channel
        }
    }

    public func ignores(
        bundleID: String,
        remoteVersion: String,
        channel: AppStoreIgnoreChannel
    ) -> Bool {
        rule(bundleID: bundleID, remoteVersion: remoteVersion, channel: channel) != nil
    }

    /// 只对「远端确有更高版本」的结论匹配；已是最新、不可用、未选择等状态不产生规则命中。
    public func matchedRule(for outcome: AppStoreUpdateOutcome) -> AppStoreUpdateIgnoreRule? {
        guard case .updateAvailable(let local, let remote, _) = outcome else { return nil }
        return rule(
            bundleID: local.bundleID,
            remoteVersion: remote.version,
            channel: .macAppStoreCN)
    }

    private static func deduplicated(_ rules: [AppStoreUpdateIgnoreRule]) -> [AppStoreUpdateIgnoreRule] {
        var seen = Set<AppStoreUpdateIgnoreRule>()
        return rules.filter { seen.insert($0).inserted }
    }

    // MARK: - 受控编解码

    private static let schemaVersion = 1

    // 接受任意键名，以便解码器暴露未知字段而不是静默忽略。
    private struct StorageKey: CodingKey {
        static let schemaVersion = Self(stringValue: "schemaVersion")
        static let rules = Self(stringValue: "rules")
        static let known: Set<String> = [schemaVersion.stringValue, rules.stringValue]

        let stringValue: String
        var intValue: Int? { nil }

        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: StorageKey.self)
        if let unexpected = container.allKeys.first(where: { !StorageKey.known.contains($0.stringValue) }) {
            throw DecodingError.dataCorruptedError(
                forKey: unexpected, in: container, debugDescription: "未知忽略规则字段")
        }
        if container.contains(.schemaVersion),
           try container.decode(Int.self, forKey: .schemaVersion) != Self.schemaVersion {
            throw DecodingError.dataCorruptedError(
                forKey: .schemaVersion, in: container, debugDescription: "不支持的忽略规则版本")
        }
        let decoded = try container.decodeIfPresent([AppStoreUpdateIgnoreRule].self, forKey: .rules) ?? []
        self.init(rules: decoded)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: StorageKey.self)
        try container.encode(Self.schemaVersion, forKey: .schemaVersion)
        try container.encode(rules, forKey: .rules)
    }
}
