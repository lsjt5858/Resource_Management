import Foundation

/// F019 · 已装软件清单的排序口径。
///
/// 只依据 CLI `uninstall --list` 直接输出、可逐条核查的字段（名称、来源、
/// 显示容量）排序。安装日期与最近使用时间不在该清单输出内，这里不读取宿主
/// 隐私索引，也不提供时间排序或推测时间。
public enum AppOrdering: String, CaseIterable, Sendable {
    case name = "名称"
    case size = "大小"
    case source = "来源"

    /// 把 CLI / 预览样例的容量显示文本换算成估算字节。
    ///
    /// 能解析出单位时返回数值；无法解析（`N/A`、`N/A (Steam-managed)`、
    /// `--`、空串等未知容量）返回 `nil`。未知容量由排序/筛选逻辑单列处理，
    /// 不当作 0 参与比较或合计。
    public static func estimatedBytes(_ display: String) -> Double? {
        let text = display.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard let match = text.wholeMatch(of: /([0-9]+(?:\.[0-9]+)?)\s*(B|KB|MB|GB|TB|PB)/),
              let value = Double(match.1), let index = ["B", "KB", "MB", "GB", "TB", "PB"].firstIndex(of: String(match.2)) else { return nil }
        let bytes = value * pow(1_000, Double(index))
        return bytes.isFinite ? bytes : nil
    }

    public func arrange(_ apps: [InstalledApp], descending: Bool) -> [InstalledApp] {
        let annotated = apps.map { ($0, self == .size ? Self.estimatedBytes($0.size.text ?? "") : nil) }
        return arrangeAnnotated(annotated, descending: descending)
    }

    // Size-filtered callers already know the parsed size. Do not parse it again.
    func arrangeAnnotated(_ annotated: [(InstalledApp, Double?)], descending: Bool) -> [InstalledApp] {
        annotated.sorted { lhs, rhs in
            Self.stableCompare(lhs: lhs, rhs: rhs, mode: self, descending: descending)
        }.map(\.0)
    }

    // MARK: - Stable comparator

    private static func stableCompare(
        lhs: (InstalledApp, Double?),
        rhs: (InstalledApp, Double?),
        mode: AppOrdering,
        descending: Bool
    ) -> Bool {
        switch mode {
        case .size:
            return sizeCompare(lhs: lhs, rhs: rhs, descending: descending)
        case .source:
            let sourceComparison = (lhs.0.source.text ?? "").localizedStandardCompare(rhs.0.source.text ?? "")
            if sourceComparison != .orderedSame {
                return descending ? sourceComparison == .orderedDescending : sourceComparison == .orderedAscending
            }
            return namePathAscending(lhs.0, rhs.0)
        case .name:
            let nameComparison = lhs.0.name.localizedStandardCompare(rhs.0.name)
            if nameComparison == .orderedSame { return lhs.0.path < rhs.0.path }
            return descending ? nameComparison == .orderedDescending : nameComparison == .orderedAscending
        }
    }

    /// 已知容量之间按方向比较；未知容量始终排在已知之后，两个方向都不例外。
    /// 未知容量之间再按名称、路径升序兜底，保证结果确定且稳定。
    private static func sizeCompare(
        lhs: (InstalledApp, Double?),
        rhs: (InstalledApp, Double?),
        descending: Bool
    ) -> Bool {
        switch (lhs.1, rhs.1) {
        case let (a?, b?) where a != b:
            return descending ? a > b : a < b
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        default:
            return namePathAscending(lhs.0, rhs.0)
        }
    }

    private static func namePathAscending(_ lhs: InstalledApp, _ rhs: InstalledApp) -> Bool {
        let comparison = lhs.name.localizedStandardCompare(rhs.name)
        if comparison == .orderedSame { return lhs.path < rhs.path }
        return comparison == .orderedAscending
    }
}
