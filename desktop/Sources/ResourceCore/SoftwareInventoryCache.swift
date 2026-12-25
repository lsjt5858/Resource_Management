import Foundation

/// 软件页上次成功清单的本地缓存：用于进入页面时立即展示旧列表，后台再刷新。
/// 缓存字段只保存展示与只读元数据，不替代卸载前的实时校验。
public struct CachedSoftwareInventory: Codable, Sendable, Equatable {
    public struct Row: Codable, Sendable, Equatable {
        public let name: String
        public let path: String
        public let bundleID: String?
        public let source: String?
        public let uninstallName: String?
        public let size: String?
        public let version: String?
        public let installedAt: Date?
        public let lastUsedAt: Date?

        public init(name: String, path: String, bundleID: String?, source: String?,
                    uninstallName: String?, size: String?, version: String?,
                    installedAt: Date?, lastUsedAt: Date?) {
            self.name = name
            self.path = path
            self.bundleID = bundleID
            self.source = source
            self.uninstallName = uninstallName
            self.size = size
            self.version = version
            self.installedAt = installedAt
            self.lastUsedAt = lastUsedAt
        }
    }

    public struct AppFingerprint: Codable, Sendable, Equatable {
        public let bundleMtime: Double?
        public let metadataMtime: Double?
        public let version: String?

        public init(bundleMtime: Double?, metadataMtime: Double?, version: String?) {
            self.bundleMtime = bundleMtime
            self.metadataMtime = metadataMtime
            self.version = version
        }
    }

    /// 官方 Mole 风格的缓存有效性证据：搜索目录 mtime 与每个 App 包的
    /// bundle / Info.plist mtime 和版本指纹。启动时只做轻量 stat 校验，
    /// 未变化直接复用完整清单，不触发全量扫描。
    public struct Evidence: Codable, Sendable, Equatable {
        public let searchPathMtimes: [String: Double]
        public let appFingerprints: [String: AppFingerprint]
        public let sourceVersion: Int
        public let preferredLanguages: [String]

        public init(searchPathMtimes: [String: Double], appFingerprints: [String: AppFingerprint],
                    sourceVersion: Int, preferredLanguages: [String]) {
            self.searchPathMtimes = searchPathMtimes
            self.appFingerprints = appFingerprints
            self.sourceVersion = sourceVersion
            self.preferredLanguages = preferredLanguages
        }
    }

    public let savedAt: Date
    public let rows: [Row]
    public let droppedRows: Int
    public let partialRows: Int
    public let evidence: Evidence?

    public init(savedAt: Date, rows: [Row], droppedRows: Int, partialRows: Int,
                evidence: Evidence? = nil) {
        self.savedAt = savedAt
        self.rows = rows
        self.droppedRows = droppedRows
        self.partialRows = partialRows
        self.evidence = evidence
    }

    public func apps() -> [InstalledApp] {
        rows.map { row in
            InstalledApp(
                name: row.name,
                path: row.path,
                bundleID: row.bundleID.map(AppField.value) ?? .unknown,
                source: row.source.map(AppField.value) ?? .unknown,
                uninstallName: row.uninstallName.map(AppField.value) ?? .unknown,
                size: row.size.map(AppField.value) ?? .unknown
            )
        }
    }

    public func metadata() -> [String: AppLocalMetadata] {
        var result: [String: AppLocalMetadata] = [:]
        for row in rows {
            result[row.path] = AppLocalMetadata(version: row.version,
                                                installedAt: row.installedAt,
                                                lastUsedAt: row.lastUsedAt)
        }
        return result
    }
}

public enum SoftwareInventoryCache {
    public static func defaultURL(fileManager: FileManager = .default) -> URL? {
        fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ResourceManagement", isDirectory: true)
            .appendingPathComponent("software-inventory-v1.json")
    }

    public static func load(from url: URL? = defaultURL()) -> CachedSoftwareInventory? {
        guard let url, let data = try? Data(contentsOf: url), data.count <= 4_194_304 else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let cached = try? decoder.decode(CachedSoftwareInventory.self, from: data),
              !cached.rows.isEmpty else { return nil }
        return cached
    }

    @discardableResult
    public static func save(apps: [InstalledApp], metadata: [String: AppLocalMetadata],
                            droppedRows: Int, partialRows: Int,
                            evidence: CachedSoftwareInventory.Evidence? = nil,
                            to url: URL? = defaultURL()) -> Bool {
        guard let url, !apps.isEmpty else { return false }
        let rows = apps.map { app -> CachedSoftwareInventory.Row in
            let meta = metadata[app.path]
            return CachedSoftwareInventory.Row(
                name: app.name,
                path: app.path,
                bundleID: app.bundle_id.text,
                source: app.source.text,
                uninstallName: app.uninstall_name.text,
                size: app.size.text,
                version: meta?.version,
                installedAt: meta?.installedAt,
                lastUsedAt: meta?.lastUsedAt
            )
        }
        let cached = CachedSoftwareInventory(savedAt: Date(), rows: rows,
                                             droppedRows: droppedRows, partialRows: partialRows,
                                             evidence: evidence)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(cached) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
