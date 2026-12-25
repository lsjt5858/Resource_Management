import Foundation

/// 原生 Swift 应用清单扫描：只枚举应用根、读取 Info.plist 与本地化名称，
/// 不调用 Bash CLI，不对整包做递归大小统计。大小由 AppSizeBackfill 在后台补齐。
/// 缓存有效性按搜索目录 mtime、每个 App 包指纹和语言签名判断，命中时启动不扫描。
public enum NativeAppInventory {
    public static let sourceVersion = 2

    public struct ScanResult: Sendable {
        public let apps: [InstalledApp]
        public let metadata: [String: AppLocalMetadata]
        public let evidence: CachedSoftwareInventory.Evidence
        public let observedAt: Date

        public init(apps: [InstalledApp], metadata: [String: AppLocalMetadata],
                    evidence: CachedSoftwareInventory.Evidence, observedAt: Date) {
            self.apps = apps
            self.metadata = metadata
            self.evidence = evidence
            self.observedAt = observedAt
        }
    }

    private static let resourceKeys: Set<URLResourceKey> = [
        .isDirectoryKey, .isSymbolicLinkKey, .creationDateKey,
        .contentAccessDateKey, .contentModificationDateKey
    ]

    // MARK: - Public API

    public static func scan(
        previous: CachedSoftwareInventory? = nil,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        preferredLanguages: [String] = Locale.preferredLanguages,
        roots: [URL]? = nil
    ) -> ScanResult {
        let previousRows = Dictionary(uniqueKeysWithValues: (previous?.rows ?? []).map { ($0.path, $0) })
        var apps: [InstalledApp] = []
        var metadata: [String: AppLocalMetadata] = [:]
        var fingerprints: [String: CachedSoftwareInventory.AppFingerprint] = [:]
        var seen: Set<String> = []

        let directRoots = Set(directSystemAppRoots().map { $0.standardizedFileURL.path })
        for root in roots ?? discoverAppRoots(home: home) {
            let rootIsDirect = directRoots.contains(root.standardizedFileURL.path)
            for appURL in discoverApps(in: root) {
                let path = appURL.standardizedFileURL.path
                guard path.hasPrefix("/"), seen.insert(path).inserted,
                      !AppInventoryVisibility.isNestedAppPath(path) else { continue }
                let infoURL = infoPlistURL(for: appURL)
                let info = infoURL.flatMap(readInfo) ?? [:]
                // 与桌面 CLI 清单的可见性一致：用户目录中的应用若声明为纯背景
                // 辅助进程且不在直接系统搜索根下，不作为可卸载主应用展示。
                if !rootIsDirect, isBackgroundOnly(info) { continue }
                let version = version(from: info)
                let fingerprint = CachedSoftwareInventory.AppFingerprint(
                    bundleMtime: mtime(appURL), metadataMtime: infoURL.flatMap(mtime), version: version
                )
                fingerprints[path] = fingerprint
                let rawID = (info["CFBundleIdentifier"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let bundleID: AppField = (rawID?.isEmpty == false) ? .value(rawID ?? "") : .unknown
                let name = displayName(appURL: appURL, info: info, preferredLanguages: preferredLanguages)
                let values = try? appURL.resourceValues(
                    forKeys: [.creationDateKey, .contentAccessDateKey]
                )
                metadata[path] = AppLocalMetadata(
                    version: version, installedAt: values?.creationDate, lastUsedAt: values?.contentAccessDate
                )
                apps.append(InstalledApp(
                    name: name, path: path, bundleID: bundleID, source: .value("App"),
                    uninstallName: .value(name), size: preservedSize(
                        for: path, fingerprint: fingerprint, previous: previous, previousRows: previousRows
                    )
                ))
            }
        }
        apps.sort { lhs, rhs in
            let comparison = lhs.name.localizedStandardCompare(rhs.name)
            return comparison == .orderedSame ? lhs.path < rhs.path : comparison == .orderedAscending
        }
        let evidence = CachedSoftwareInventory.Evidence(
            searchPathMtimes: searchPathMtimes(home: home, roots: roots),
            appFingerprints: fingerprints,
            sourceVersion: sourceVersion,
            preferredLanguages: preferredLanguages
        )
        return ScanResult(apps: apps, metadata: metadata, evidence: evidence, observedAt: Date())
    }

    /// 启动时只做目录 mtime、App 包/Info.plist mtime 和版本比对；任一变化即失效。
    public static func isCacheValid(
        evidence: CachedSoftwareInventory.Evidence?,
        apps: [InstalledApp],
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        preferredLanguages: [String] = Locale.preferredLanguages,
        roots: [URL]? = nil
    ) -> Bool {
        guard let evidence, evidence.sourceVersion == sourceVersion,
              evidence.preferredLanguages == preferredLanguages,
              !apps.isEmpty,
              evidence.searchPathMtimes == searchPathMtimes(home: home, roots: roots) else { return false }
        for app in apps {
            guard AppInventoryVisibility.isBundleDirectory(path: app.path),
                  !AppInventoryVisibility.isNestedAppPath(app.path),
                  let current = appFingerprint(path: app.path),
                  let stored = evidence.appFingerprints[app.path],
                  stored == current else { return false }
        }
        return true
    }

    // MARK: - Discovery

    private static func staticAppRoots(home: URL) -> [URL] {
        [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            home.appendingPathComponent("Applications", isDirectory: true),
            URL(fileURLWithPath: "/Library/Input Methods", isDirectory: true),
            home.appendingPathComponent("Library/Input Methods", isDirectory: true),
            home.appendingPathComponent("Library/Containers/io.playcover.PlayCover/Applications", isDirectory: true),
        ]
    }

    private static func directSystemAppRoots() -> [URL] {
        [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/Library/Input Methods", isDirectory: true),
        ] + externalVolumeAppRoots()
    }

    private static func isBackgroundOnly(_ info: [String: Any]) -> Bool {
        if let flag = info["LSBackgroundOnly"] as? Bool { return flag }
        if let number = info["LSBackgroundOnly"] as? NSNumber { return number.boolValue }
        if let text = info["LSBackgroundOnly"] as? String {
            return ["1", "yes", "true"].contains(text.lowercased())
        }
        return false
    }

    private static func externalVolumeAppRoots() -> [URL] {
        let fm = FileManager.default
        let volumes = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        guard let entries = try? fm.contentsOfDirectory(
            at: volumes, includingPropertiesForKeys: Array(resourceKeys), options: [.skipsHiddenFiles]
        ) else { return [] }
        var roots: [URL] = []
        for volume in entries.sorted(by: { $0.path < $1.path }) {
            let name = volume.lastPathComponent
            if name == "com.apple.TimeMachine.localsnapshots" { continue }
            guard let values = try? volume.resourceValues(forKeys: resourceKeys),
                  values.isDirectory == true, values.isSymbolicLink != true else { continue }
            let root = volume.appendingPathComponent("Applications", isDirectory: true)
            if isDirectory(root) { roots.append(root) }
        }
        return roots
    }

    static func discoverAppRoots(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        var seen: Set<String> = []
        return (staticAppRoots(home: home) + externalVolumeAppRoots()).filter {
            seen.insert($0.standardizedFileURL.path).inserted
        }
    }

    static func searchPathMtimes(
        home: URL = FileManager.default.homeDirectoryForCurrentUser, roots: [URL]? = nil
    ) -> [String: Double] {
        var urls: [URL]
        if let roots {
            urls = roots
        } else {
            urls = staticAppRoots(home: home)
            urls.append(contentsOf: [
                URL(fileURLWithPath: "/Volumes", isDirectory: true),
                URL(fileURLWithPath: "/opt/homebrew/Caskroom", isDirectory: true),
            ])
            urls.append(contentsOf: externalVolumeAppRoots())
        }
        var result: [String: Double] = [:]
        for url in urls where isDirectory(url) {
            let path = url.standardizedFileURL.path
            if result[path] == nil { result[path] = mtime(url) ?? 0 }
        }
        return result
    }

    private static func discoverApps(in root: URL) -> [URL] {
        let fm = FileManager.default
        guard isDirectory(root) else { return [] }
        var apps: [URL] = []
        // 与 CLI 发现深度一致：根下最多三层，且不进入已识别的 .app 包。
        var stack: [(URL, Int)] = [(root, 0)]
        while let (directory, depth) = stack.popLast() {
            guard depth < 3,
                  let children = try? fm.contentsOfDirectory(
                      at: directory, includingPropertiesForKeys: Array(resourceKeys), options: [.skipsHiddenFiles]
                  ) else { continue }
            for child in children.sorted(by: { $0.path < $1.path }) {
                guard let values = try? child.resourceValues(forKeys: resourceKeys),
                      values.isDirectory == true, values.isSymbolicLink != true else { continue }
                if child.lastPathComponent.lowercased().hasSuffix(".app") {
                    apps.append(child)
                } else if depth + 1 < 3 {
                    stack.append((child, depth + 1))
                }
            }
        }
        return apps
    }

    // MARK: - Bundle metadata

    private static func infoPlistURL(for appURL: URL) -> URL? {
        let nested = appURL.appendingPathComponent("Contents/Info.plist")
        if isRegularFile(nested) { return nested }
        let flat = appURL.appendingPathComponent("Info.plist")
        return isRegularFile(flat) ? flat : nil
    }

    private static func appFingerprint(path: String) -> CachedSoftwareInventory.AppFingerprint? {
        let url = URL(fileURLWithPath: path)
        guard isDirectory(url), !isSymbolicLink(url) else { return nil }
        let infoURL = infoPlistURL(for: url)
        let info = infoURL.flatMap(readInfo) ?? [:]
        return CachedSoftwareInventory.AppFingerprint(
            bundleMtime: mtime(url), metadataMtime: infoURL.flatMap(mtime), version: version(from: info)
        )
    }

    private static func preservedSize(
        for path: String, fingerprint: CachedSoftwareInventory.AppFingerprint,
        previous: CachedSoftwareInventory?, previousRows: [String: CachedSoftwareInventory.Row]
    ) -> AppField {
        guard let row = previousRows[path], let size = row.size,
              AppOrdering.estimatedBytes(size) != nil else { return .unknown }
        if let previousFingerprint = previous?.evidence?.appFingerprints[path],
           previousFingerprint != fingerprint { return .unknown }
        return .value(size)
    }

    private static func readInfo(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count <= 1_048_576,
              let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        else { return nil }
        return object as? [String: Any]
    }

    private static func version(from info: [String: Any]) -> String? {
        for key in ["CFBundleShortVersionString", "CFBundleVersion"] {
            if let raw = info[key] as? String {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }

    private static func mtime(_ url: URL) -> Double? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate?.timeIntervalSince1970
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private static func isRegularFile(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    private static func isSymbolicLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    }

    // MARK: - Display name

    private static func cleanName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        value = value.replacingOccurrences(of: "|", with: "-")
        value = value.replacingOccurrences(of: "\t", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
        guard !value.isEmpty, value != "(null)", !value.hasPrefix("/"), !value.hasPrefix(".") else { return nil }
        return value
    }

    static func displayName(appURL: URL, info: [String: Any], preferredLanguages: [String]) -> String {
        if let localized = localizedBundleName(appURL: appURL, info: info, preferredLanguages: preferredLanguages),
           let name = cleanName(localized) {
            return name
        }
        if let display = cleanName(info["CFBundleDisplayName"] as? String) { return display }
        let fileName = appURL.deletingPathExtension().lastPathComponent
        if !fileName.isEmpty, !fileName.hasPrefix(".") { return fileName }
        if let bundleName = cleanName(info["CFBundleName"] as? String) { return bundleName }
        return fileName
    }

    private static func localizedBundleName(
        appURL: URL, info: [String: Any], preferredLanguages: [String]
    ) -> String? {
        let resources = appURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        guard isDirectory(resources) else { return nil }
        let fm = FileManager.default
        var devRegion = (info["CFBundleDevelopmentRegion"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        switch devRegion {
        case "English": devRegion = "en"
        case "Japanese": devRegion = "ja"
        case "French": devRegion = "fr"
        case "German": devRegion = "de"
        default: break
        }
        let devBase = devRegion.split(separator: "-").first.map(String.init) ?? devRegion

        var lproj: URL?
        for language in preferredLanguages where !language.isEmpty {
            for candidate in lprojCandidates(language) {
                let directory = resources.appendingPathComponent("\(candidate).lproj", isDirectory: true)
                if isDirectory(directory) { lproj = directory; break }
            }
            if lproj != nil { break }
            let base = language.split(separator: "-").first.map(String.init) ?? language
            if !devBase.isEmpty, base == devBase {
                let baseDirectory = resources.appendingPathComponent("Base.lproj", isDirectory: true)
                if isDirectory(baseDirectory) { lproj = baseDirectory; break }
            }
        }
        guard let lproj else { return nil }
        let stringsURL = lproj.appendingPathComponent("InfoPlist.strings")
        guard fm.fileExists(atPath: stringsURL.path) else { return nil }
        let strings = readStrings(stringsURL)
        if let display = strings["CFBundleDisplayName"], !display.isEmpty, display != "(null)" {
            return display
        }
        if let name = strings["CFBundleName"], !name.isEmpty, name != "(null)" { return name }
        return nil
    }

    static func lprojCandidates(_ tag: String) -> [String] {
        guard !tag.isEmpty else { return [] }
        let base = tag.split(separator: "-").first.map(String.init) ?? tag
        var rest = tag.hasPrefix(base) ? String(tag.dropFirst(base.count)) : ""
        if rest.hasPrefix("-") { rest.removeFirst() }
        var script = ""
        var region = ""
        if !rest.isEmpty {
            let second = rest.split(separator: "-").first.map(String.init) ?? rest
            if second.range(of: "^[A-Z][a-z]{3}$", options: .regularExpression) != nil {
                script = second
                var remainder = rest.hasPrefix(second) ? String(rest.dropFirst(second.count)) : ""
                if remainder.hasPrefix("-") { remainder.removeFirst() }
                region = remainder
            } else {
                region = second
            }
        }
        var result = [tag, tag.replacingOccurrences(of: "-", with: "_")]
        if !script.isEmpty {
            result.append("\(base)-\(script)")
            result.append("\(base)_\(script)")
        }
        if !region.isEmpty {
            result.append("\(base)_\(region)")
            result.append("\(base)-\(region)")
        }
        result.append(base)
        return result
    }

    private static func readStrings(_ url: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count <= 1_048_576 else { return [:] }
        if let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
           let dictionary = object as? [String: Any] {
            return dictionary.compactMapValues { $0 as? String }
        }
        // 兜底：老式 UTF-16/UTF-8 strings 文件按 key = "value"; 提取显示名字段。
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else { return [:] }
        var result: [String: String] = [:]
        let pattern = #""([^"]+)"\s*=\s*"((?:\\"|[^"])*)";"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [:] }
        let range = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: range) {
            guard let keyRange = Range(match.range(at: 1), in: text),
                  let valueRange = Range(match.range(at: 2), in: text) else { continue }
            let value = String(text[valueRange])
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
            result[String(text[keyRange])] = value
        }
        return result
    }
}
