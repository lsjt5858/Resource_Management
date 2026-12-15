import Foundation

/// A preview, not permission to remove anything. No cleanup command is used.
public enum CandidateScan {
    public enum Category: String, CaseIterable, Sendable {
        case dependencies = "依赖目录"
        case build = "构建产物"
        case testCache = "测试与检查缓存"
    }

    public enum Limitation: String, CaseIterable, Sendable {
        case protectedContent = "跳过链接、包、云端项目、Git 元数据或其他卷的内容"
        case unreadable = "部分内容不可读取或无法测量"
        case budget = "达到扫描时间或条目上限"
    }

    public struct Item: Identifiable, Sendable {
        public var id: String { url.path }
        public let url: URL
        public let category: Category
        public let reason: String
        public let matchedMarkers: [String]
        public let measuredBytes: Int64
        public let limitations: Set<Limitation>
        public internal(set) var evidence: CandidateEvidence = .unknown(.incompleteMeasurement)
        public var complete: Bool { limitations.isEmpty }
    }

    public struct Report: Sendable {
        public let items: [Item]
        public let complete: Bool
    }

    public enum ScanError: LocalizedError {
        case unsupportedDirectory
        public var errorDescription: String? { "请选择本地磁盘上的实际项目目录，不支持卷根目录、用户主目录、符号链接或云盘目录。" }
    }

    private struct Rule {
        let name: String
        let matches: [String]
        let category: Category
        let reason: String
    }

    private static let rules = [
        Rule(name: "node_modules", matches: ["package-lock.json", "npm-shrinkwrap.json", "pnpm-lock.yaml", "yarn.lock", "bun.lock", "bun.lockb"], category: .dependencies, reason: "同目录检测到 package.json 和依赖锁文件。"),
        Rule(name: ".next", matches: ["next.config.js", "next.config.mjs", "next.config.ts", "next.config.cjs"], category: .build, reason: "同目录检测到 package.json 和 Next.js 配置。"),
        Rule(name: ".pytest_cache", matches: ["pyproject.toml", "pytest.ini", "setup.cfg", "tox.ini"], category: .testCache, reason: "同目录检测到 Python 项目或测试配置。"),
        Rule(name: ".mypy_cache", matches: ["pyproject.toml", "mypy.ini", ".mypy.ini"], category: .testCache, reason: "同目录检测到 Python 项目或 mypy 配置。"),
        Rule(name: ".ruff_cache", matches: ["pyproject.toml", "ruff.toml", ".ruff.toml"], category: .testCache, reason: "同目录检测到 Python 项目或 Ruff 配置。"),
    ]

    private static let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .isPackageKey, .isUbiquitousItemKey, .volumeIsLocalKey, .volumeIdentifierKey, .volumeURLKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]

    /// F040 · 与正式候选扫描使用同一套项目标记规则，只读取标记的元信息。
    public static func projectMarkerExists(forDirectoryNamed directoryName: String, at projectRoot: URL) -> Bool {
        guard let rule = rules.first(where: { $0.name == directoryName }) else { return false }
        return !projectMarkers(for: rule, at: projectRoot).isEmpty
    }

    private static func projectMarkers(for rule: Rule, at projectRoot: URL) -> [String] {
        func isRegularMarker(_ name: String) -> Bool {
            let values = try? projectRoot.appendingPathComponent(name)
                .resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            return values?.isRegularFile == true && values?.isSymbolicLink != true
        }
        let markers = rule.matches.filter(isRegularMarker)
        guard !markers.isEmpty else { return [] }
        if rule.category == .testCache { return markers }
        return isRegularMarker("package.json") ? ["package.json"] + markers : []
    }

    @concurrent public static func scan(_ chosen: URL, excluding exclusions: CandidateExclusions = CandidateExclusions()) async throws -> Report {
        try Task.checkCancellation()
        guard chosen.isFileURL else { throw ScanError.unsupportedDirectory }
        let root = chosen.standardizedFileURL
        let resolved = root.resolvingSymlinksInPath().standardizedFileURL
        let spellingIsAlias = root.path != resolved.path && !["/var/", "/tmp/"].contains(where: { root.path.hasPrefix($0) && resolved.path == "/private" + root.path })
        let blockedPrefixes = ["/System", "/Library", "/private/etc", "/private/var/db", "/usr", "/bin", "/sbin"]
        let protectedComponent = resolved.pathComponents.contains { ["cloudstorage", "mobile documents", ".trash", ".trashes", ".git"].contains($0.lowercased()) || $0.lowercased().hasSuffix(".app") }
        guard !spellingIsAlias, !protectedComponent,
              !blockedPrefixes.contains(where: { resolved.path == $0 || resolved.path.hasPrefix($0 + "/") }),
              resolved.pathComponents.count > 2,
              resolved.path != FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path,
              let rootValues = try? resolved.resourceValues(forKeys: keys),
              rootValues.isDirectory == true, rootValues.isSymbolicLink != true, rootValues.isPackage != true,
              rootValues.isUbiquitousItem != true, rootValues.volumeIsLocal == true,
              let volumeRoot = rootValues.volume?.resolvingSymlinksInPath().standardizedFileURL,
              resolved.path != volumeRoot.path,
              let rootIdentity = CandidateDirectoryIdentity(resolved),
              let volume = rootValues.volumeIdentifier as? NSObject else { throw ScanError.unsupportedDirectory }

        let fm = FileManager.default
        let deadline = ProcessInfo.processInfo.systemUptime + 8
        var visited = 0
        var partial = false
        var items: [Item] = []
        var identities: [String: CandidateDirectoryIdentity] = [:]
        func budget() throws -> Bool {
            try Task.checkCancellation()
            if visited >= 20_000 || ProcessInfo.processInfo.systemUptime >= deadline { partial = true; return false }
            visited += 1
            return true
        }
        for rule in rules {
            let candidate = resolved.appendingPathComponent(rule.name, isDirectory: true)
            if exclusions.excludesCandidate(candidate, category: rule.category) {
                try Task.checkCancellation()
                continue
            }
            guard try budget() else { break }
            let markers = projectMarkers(for: rule, at: resolved)
            guard !markers.isEmpty else { continue }
            guard let v = try? candidate.resourceValues(forKeys: keys), v.isDirectory == true else { continue }
            guard v.isSymbolicLink != true, v.isPackage != true, v.isUbiquitousItem != true,
                  (v.volumeIdentifier as? NSObject) == volume,
                  candidate.resolvingSymlinksInPath().path == candidate.path,
                  let identity = CandidateDirectoryIdentity(candidate) else { partial = true; continue }
            var limitations: Set<Limitation> = []
            var bytes: Int64 = 0
            if let walker = fm.enumerator(at: candidate, includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, _ in limitations.insert(.unreadable); return true }) {
                while let url = walker.nextObject() as? URL {
                    guard try budget() else { limitations.insert(.budget); break }
                    guard let meta = try? url.resourceValues(forKeys: keys) else { limitations.insert(.unreadable); walker.skipDescendants(); continue }
                    if meta.isSymbolicLink == true || meta.isPackage == true || meta.isUbiquitousItem == true ||
                       url.lastPathComponent.lowercased() == ".git" || (meta.volumeIdentifier as? NSObject) != volume {
                        limitations.insert(.protectedContent); walker.skipDescendants(); continue
                    }
                    if meta.isRegularFile == true {
                        if let size = meta.totalFileAllocatedSize ?? meta.fileAllocatedSize, size >= 0 {
                            let (sum, overflow) = bytes.addingReportingOverflow(Int64(size))
                            if overflow { limitations.insert(.unreadable); break }
                            bytes = sum
                        } else { limitations.insert(.unreadable) }
                    }
                }
            } else { limitations.insert(.unreadable) }
            if !limitations.isEmpty { partial = true }
            items.append(Item(url: candidate, category: rule.category, reason: rule.reason, matchedMarkers: markers, measuredBytes: bytes, limitations: limitations))
            if limitations.isEmpty { identities[candidate.path] = identity }
        }

        func unchanged(_ item: Item) -> Bool {
            guard let identity = identities[item.id] else { return false }
            return CandidateDirectoryIdentity(resolved) == rootIdentity && CandidateDirectoryIdentity(item.url) == identity
        }
        let git = try await CandidateEvidenceProbe.gitTracking(
            at: resolved, candidates: items.filter(unchanged).map(\.url), deadline: deadline
        )
        for index in items.indices where items[index].complete {
            try Task.checkCancellation()
            let item = items[index]
            guard unchanged(item), let tracking = git[item.id] else {
                items[index].evidence = .unknown(.changed)
                continue
            }
            let handles = try await CandidateEvidenceProbe.openHandles(at: item.url, deadline: deadline)
            items[index].evidence = CandidateEvidence(openHandles: handles, gitTracking: tracking)
        }
        // A replacement must not inherit another directory's measurement or evidence.
        for index in items.indices where items[index].complete && !unchanged(items[index]) {
            items[index].evidence = .unknown(.changed)
        }
        try Task.checkCancellation()
        return Report(items: items, complete: !partial)
    }
}
