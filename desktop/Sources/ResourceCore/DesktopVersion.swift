import Foundation

/// 桌面端展示版本号。优先读取应用包 Info.plist 的 CFBundleShortVersionString，
/// 使用 `swift run` 或未写入版本元数据时回退到当前发布版本，避免右上角为空。
public enum DesktopVersion {
    public static let fallback = "1.0.0"

    public static func current(_ info: [String: Any]? = Bundle.main.infoDictionary) -> String {
        guard let raw = info?["CFBundleShortVersionString"] as? String else { return fallback }
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") { trimmed.removeFirst() }
        guard !trimmed.isEmpty, trimmed.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
            return fallback
        }
        return trimmed
    }

    public static func display(_ info: [String: Any]? = Bundle.main.infoDictionary) -> String {
        "v\(current(info))"
    }
}
