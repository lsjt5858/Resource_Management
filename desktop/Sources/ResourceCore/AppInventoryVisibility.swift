import Foundation

/// 软件页展示口径：只保留可验证的主应用目录，过滤别名/非目录条目、嵌套在
/// 其他 `.app` 包内的 helper，以及与应用包内 helper 声明的精确 Bundle ID 相同
/// 的伴随条目。只做精确证据匹配，不按厂商前缀或相似名称猜测。
public enum AppInventoryVisibility {
    /// 轻量磁盘形态过滤：条目必须是实际存在的目录，且不在另一个应用包内。
    /// 供缓存首屏与后台富化前同步过滤，不读取 Info.plist。
    public static func filterOnDisk(_ apps: [InstalledApp]) -> [InstalledApp] {
        apps.filter { isBundleDirectory(path: $0.path) && !isNestedAppPath($0.path) }
    }

    public static func isBundleDirectory(path: String) -> Bool {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return false }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// 路径的祖先目录中出现 `.app` 目录，说明它是嵌套在应用包内的 helper/伴随包。
    public static func isNestedAppPath(_ path: String) -> Bool {
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        guard components.count > 1 else { return false }
        return components.dropLast().contains { $0.lowercased().hasSuffix(".app") }
    }

    /// 读取每个候选包自己的主 Info.plist 与包内内嵌 `.app` 的 Info.plist；
    /// 若某候选的 Bundle ID 与另一个应用包内 helper 声明的 ID 完全一致，则它只是
    /// helper/伴随副本。主应用自身即使出现在 helper 列表中也不会被误删。
    public static func filterExactHelpers(_ apps: [InstalledApp]) -> [InstalledApp] {
        let visible = filterOnDisk(apps)
        guard visible.count > 1 else { return visible }
        var helperIDsByParent: [String: Set<String>] = [:]
        for app in visible {
            guard let bundleID = app.bundle_id.text, !bundleID.isEmpty, bundleID != "unknown" else { continue }
            let identity = AppBundleIdentity.read(appPath: app.path, fallbackName: app.name,
                                                  fallbackBundleID: bundleID)
            for helperID in identity.helperBundleIDs {
                helperIDsByParent[helperID, default: []].insert(app.path)
            }
        }
        guard !helperIDsByParent.isEmpty else { return visible }
        return visible.filter { app in
            guard let bundleID = app.bundle_id.text,
                  let parents = helperIDsByParent[bundleID] else { return true }
            return parents.contains(app.path)
        }
    }
}
