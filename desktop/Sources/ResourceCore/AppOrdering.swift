import Foundation

public enum AppOrdering: String, CaseIterable, Sendable {
    case name = "名称", size = "大小"

    public static func estimatedBytes(_ display: String) -> Double? {
        let text = display.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard let match = text.wholeMatch(of: /([0-9]+(?:\.[0-9]+)?)\s*(B|KB|MB|GB|TB|PB)/),
              let value = Double(match.1), let index = ["B", "KB", "MB", "GB", "TB", "PB"].firstIndex(of: String(match.2)) else { return nil }
        let bytes = value * pow(1_000, Double(index))
        return bytes.isFinite ? bytes : nil
    }

    public func arrange(_ apps: [InstalledApp], descending: Bool) -> [InstalledApp] {
        let annotated = apps.map { ($0, Self.estimatedBytes($0.size)) }
        return annotated.sorted { lhs, rhs in
            if self == .size {
                switch (lhs.1, rhs.1) {
                case let (a?, b?) where a != b: return descending ? a > b : a < b
                case (_?, nil): return true
                case (nil, _?): return false
                default: break
                }
            }
            let comparison = lhs.0.name.localizedStandardCompare(rhs.0.name)
            if comparison == .orderedSame { return lhs.0.path < rhs.0.path }
            return (self == .name && descending) ? comparison == .orderedDescending : comparison == .orderedAscending
        }.map(\.0)
    }
}
