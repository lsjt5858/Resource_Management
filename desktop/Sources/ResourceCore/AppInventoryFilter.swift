import Foundation

/// F019 · 已装软件清单的容量过滤口径。
///
/// `known` 只保留 CLI 给出可解析容量单位的条目；`unknown` 只保留容量未知
/// 条目。未知容量单列，不当作 0，也不并入已知容量集合。
public enum AppSizeFilter: String, CaseIterable, Sendable {
    case all = "全部容量"
    case known = "容量已知"
    case unknown = "容量未知"
}

/// F019 · 清单搜索 / 来源 / 容量联合筛选与排序的纯函数入口。
///
/// 所有条件取交集（AND）：来源为 CLI 直出字段的精确匹配；搜索为大小写不
/// 敏感的子串匹配，命中名称、Bundle ID 或卸载名；容量按是否可解析出单位
/// 区分。排序委托给 `AppOrdering.arrange`，兜底键为名称 + 路径，结果稳定。
public enum AppInventoryFilter {
    /// 来源下拉的首项：不过滤来源。
    public static let allSources = "全部来源"

    /// 清单内出现过的来源，去重并按字典序排列，首项固定为 `全部来源`。
    public static func sourceOptions(in apps: [InstalledApp]) -> [String] {
        [allSources] + Set(apps.compactMap { $0.source.text }).sorted()
    }

    public static func matchesQuery(_ app: InstalledApp, query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return matchesTrimmedQuery(app, query: trimmed)
    }

    private static func matchesTrimmedQuery(_ app: InstalledApp, query: String) -> Bool {
        guard !query.isEmpty else { return true }
        return [app.name, app.bundle_id.text, app.uninstall_name.text].compactMap { $0 }.contains {
            $0.localizedCaseInsensitiveContains(query)
        }
    }

    public static func matchesSource(_ app: InstalledApp, source: String) -> Bool {
        source == allSources || app.source.text == source
    }

    public static func matchesSize(_ app: InstalledApp, filter: AppSizeFilter) -> Bool {
        switch filter {
        case .all:
            return true
        case .known:
            return AppOrdering.estimatedBytes(app.size.text ?? "") != nil
        case .unknown:
            return AppOrdering.estimatedBytes(app.size.text ?? "") == nil
        }
    }

    /// 联合筛选后再排序。输入顺序在同键时被保留为兜底顺序的一部分。
    public static func apply(
        _ apps: [InstalledApp],
        query: String,
        source: String,
        size: AppSizeFilter,
        ordering: AppOrdering,
        descending: Bool
    ) -> [InstalledApp] {
        let needsSize = size != .all || ordering == .size
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered: [(InstalledApp, Double?)] = apps.compactMap { app in
            guard matchesSource(app, source: source), matchesTrimmedQuery(app, query: search) else { return nil }
            let bytes = needsSize ? AppOrdering.estimatedBytes(app.size.text ?? "") : nil
            switch size {
            case .known where bytes == nil, .unknown where bytes != nil: return nil
            default: return (app, bytes)
            }
        }
        return ordering.arrangeAnnotated(filtered, descending: descending)
    }
}
