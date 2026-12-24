import Foundation

/// 软件页只读本地元数据：版本来自应用包 Info.plist，安装日期取创建时间，
/// 最近使用取目录最后访问时间；字段不可读时为 nil，不猜测、不读其他隐私索引。
public struct AppLocalMetadata: Equatable, Sendable {
    public let version: String?
    public let installedAt: Date?
    public let lastUsedAt: Date?

    public init(version: String?, installedAt: Date?, lastUsedAt: Date?) {
        self.version = version
        self.installedAt = installedAt
        self.lastUsedAt = lastUsedAt
    }

    public static let unavailable = AppLocalMetadata(version: nil, installedAt: nil, lastUsedAt: nil)

    public static func loadAll(_ apps: [InstalledApp]) -> [String: AppLocalMetadata] {
        var result: [String: AppLocalMetadata] = [:]
        for app in apps { result[app.path] = load(path: app.path) }
        return result
    }

    public static func load(path: String) -> AppLocalMetadata {
        let url = URL(fileURLWithPath: path)
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentAccessDateKey, .isDirectoryKey])
        let version = bundleVersion(at: url)
        return AppLocalMetadata(
            version: version,
            installedAt: values?.creationDate,
            lastUsedAt: values?.contentAccessDate
        )
    }

    private static func bundleVersion(at appURL: URL) -> String? {
        let plist = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist, options: .mappedIfSafe), data.count <= 1_048_576,
              let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let info = object as? [String: Any] else { return nil }
        for key in ["CFBundleShortVersionString", "CFBundleVersion"] {
            if let raw = info[key] as? String {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }

    public static func relativeLabel(_ date: Date?, now: Date = Date()) -> String? {
        guard let date, date.timeIntervalSince1970.isFinite else { return nil }
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "刚刚" }
        if seconds < 3_600 { return "\(Int(seconds / 60)) 分钟前" }
        if seconds < 86_400 { return "\(Int(seconds / 3_600)) 小时前" }
        let days = Int(seconds / 86_400)
        if days < 30 { return "\(days) 天前" }
        if days < 365 { return "\(days / 30) 个月前" }
        return "\(days / 365) 年前"
    }

    public static func dateLabel(_ date: Date?) -> String? {
        guard let date, date.timeIntervalSince1970.isFinite else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}
