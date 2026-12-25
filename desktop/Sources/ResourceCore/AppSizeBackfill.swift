import Foundation

/// 软件页未知容量的后台补齐。只在后台对未知大小的真实应用包执行有界的只读
/// `du -skP`，不阻塞旧清单首屏；超时、失败、符号链接或可能触发其他 App 数据
/// 授权提示的容器路径一律保持未知，不用部分下界冒充精确大小。
public enum AppSizeBackfill {
    public static let defaultTimeout: TimeInterval = 8
    public static let defaultConcurrency = 4

    public static func needsSize(_ app: InstalledApp) -> Bool {
        switch app.size {
        case .unknown:
            return true
        case .value(let text):
            if text.localizedCaseInsensitiveContains("Steam-managed") { return false }
            return AppOrdering.estimatedBytes(text) == nil
        case .invalid:
            return false
        }
    }

    public static func isMeasurableBundle(_ path: String) -> Bool {
        guard path.hasPrefix("/"), !path.utf8.contains(0),
              !AppInventoryVisibility.isNestedAppPath(path) else { return false }
        let components = path.split(separator: "/")
        for index in components.indices {
            guard components[index] == "Library" else { continue }
            if index + 1 < components.count, components[index + 1] == "Containers" { return false }
            if index + 2 < components.count, components[index + 1] == "Group",
               components[index + 2] == "Containers" { return false }
        }
        let url = URL(fileURLWithPath: path)
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink != true else { return false }
        return true
    }

    /// 与 CLI `human_size` 保持同一显示口径，仅用于替换未知容量文本。
    public static func formattedSize(kilobytes: Int) -> String? {
        guard kilobytes > 0,
              let kb = Int64(exactly: kilobytes),
              kb <= Int64.max / 1024 / 1000 else { return nil }
        let bytes = kb * 1024
        if bytes >= 1_000_000_000 {
            let scaled = (bytes * 100 + 500_000_000) / 1_000_000_000
            return "\(scaled / 100).\(String(format: "%02d", Int(scaled % 100)))GB"
        }
        if bytes >= 1_000_000 {
            let scaled = (bytes * 10 + 500_000) / 1_000_000
            return "\(scaled / 10).\(String(format: "%01d", Int(scaled % 10)))MB"
        }
        if bytes >= 1000 {
            return "\((bytes + 500) / 1000)KB"
        }
        return "\(bytes)B"
    }

    public static func measure(path: String, timeout: TimeInterval = defaultTimeout) async -> String? {
        guard timeout > 0, isMeasurableBundle(path) else { return nil }
        let du = URL(fileURLWithPath: "/usr/bin/du")
        guard let result = try? await BoundedReadCommand.run(
            du, arguments: ["-skP", path], timeout: timeout
        ), result.status == 0 else { return nil }
        guard let text = String(data: result.stdout, encoding: .utf8),
              let line = text.split(whereSeparator: \.isNewline).first,
              let field = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).first,
              let kilobytes = Int(field), kilobytes > 0 else { return nil }
        return formattedSize(kilobytes: kilobytes)
    }

    /// 只测量大小未知的条目；有界并发，取消时终止未完成的外部测量。
    public static func measureUnknownSizes(
        apps: [InstalledApp], timeout: TimeInterval = defaultTimeout,
        maxConcurrent: Int = defaultConcurrency
    ) async -> [String: String] {
        var seen: Set<String> = []
        let targets = apps.filter(needsSize).map(\.path).filter { seen.insert($0).inserted }
        guard !targets.isEmpty else { return [:] }
        let limit = max(1, maxConcurrent)
        return await withTaskGroup(of: (String, String?).self) { group in
            var nextIndex = 0
            while nextIndex < min(limit, targets.count) {
                let path = targets[nextIndex]
                nextIndex += 1
                group.addTask { (path, await measure(path: path, timeout: timeout)) }
            }
            var result: [String: String] = [:]
            while let (path, size) = await group.next() {
                if Task.isCancelled {
                    group.cancelAll()
                    return [:]
                }
                if let size { result[path] = size }
                if nextIndex < targets.count {
                    let next = targets[nextIndex]
                    nextIndex += 1
                    group.addTask { (next, await measure(path: next, timeout: timeout)) }
                }
            }
            return result
        }
    }
}

public extension InstalledApp {
    func withSize(_ size: String) -> InstalledApp {
        InstalledApp(name: name, path: path, bundleID: bundle_id, source: source,
                     uninstallName: uninstall_name, size: .value(size))
    }
}
