import Darwin
import Foundation

/// F014. Fixed metadata-only inventory. No file contents, commands, or mutation.
public enum AIDataInventory {
    public enum Category: String, Sendable {
        case cache = "缓存", versions = "版本目录（未判定新旧）", sessions = "会话数据", worktrees = "工作树"
        case appCache = "应用缓存", browserCache = "浏览器缓存", appLogs = "用户日志", developerCache = "开发工具缓存"
    }

    public struct Item: Identifiable, Equatable, Sendable {
        public enum State: Equatable, Sendable { case measured, partial, unavailable }
        public let id: String
        public let tool: String
        public let path: String
        public let category: Category
        public let state: State
        public let logicalBytes: UInt64?
        public let reason: String?
        struct Identity: Equatable, Sendable {
            let device: dev_t, inode: ino_t, birthSeconds: Int, birthNanoseconds: Int
            init(_ s: stat) { device = s.st_dev; inode = s.st_ino; birthSeconds = s.st_birthtimespec.tv_sec; birthNanoseconds = s.st_birthtimespec.tv_nsec }
        }
        var scannedIdentity: Identity? = nil

        /// Reopen the scanned canonical path without following any directory symlink.
        /// Only Finder selection uses this; copying a historical path need not open it.
        public func verifiedRevealURL() -> URL? {
            guard let scannedIdentity, path.hasPrefix("/"), path != "/" else { return nil }
            var fd = Darwin.open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            for part in path.split(separator: "/") {
                guard part != ".", part != ".." else { return nil }
                let next = openat(fd, String(part), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else { return nil }
                close(fd); fd = next
            }
            var s = stat()
            guard fstat(fd, &s) == 0, scannedIdentity == Identity(s) else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
    }

    public enum ScanError: LocalizedError { case invalidRoot
        public var errorDescription: String? { "无法打开所选本地目录，请重新选择。" }
    }

    private struct Rule {
        let tool: String
        let category: Category
        let root: String
        let leaf: String
        init(_ tool: String, _ category: Category, _ root: String, _ leaf: String) {
            self.tool = tool; self.category = category; self.root = root; self.leaf = leaf
        }
    }

    private static let rules: [Rule] = [
        .init("Claude Desktop", .cache, "Library/Application Support/Claude", "Cache"),
        .init("Claude Desktop", .cache, "Library/Application Support/Claude", "Code Cache"),
        .init("Claude Desktop", .cache, "Library/Application Support/Claude", "GPUCache"),
        .init("Claude Code", .versions, ".local/share/claude", "versions"),
        .init("Claude Code", .sessions, ".claude", "projects"),
        .init("Claude Code", .worktrees, ".claude", "worktrees"),
        .init("Codex", .sessions, ".codex", "sessions"),
        .init("Codex", .sessions, ".codex", "archived_sessions"),
        .init("Codex", .worktrees, ".codex", "worktrees"),
        .init("OpenCode", .cache, ".cache", "opencode"),
        .init("Cursor", .cache, "Library/Application Support/Cursor", "Cache"),
        .init("Cursor", .cache, "Library/Application Support/Cursor", "Code Cache"),
        .init("Cursor", .cache, "Library/Application Support/Cursor", "GPUCache"),
        .init("Cursor", .cache, "Library/Application Support/Cursor", "CachedData"),
        .init("Cursor", .cache, "Library/Application Support/Cursor", "CachedExtensionVSIXs")
    ]

    // Fixed roots only: never enumerate top-level Library/Caches, Logs, or a browser profile.
    private static let macRules: [Rule] = [
        .init("地图", .appCache, "Library/Caches", "com.apple.Maps"),
        .init("App Store", .appCache, "Library/Caches", "com.apple.appstore"),
        .init("Chrome", .browserCache, "Library/Caches/Google", "Chrome"),
        .init("Firefox", .browserCache, "Library/Caches", "Firefox"),
        .init("诊断报告", .appLogs, "Library/Logs", "DiagnosticReports"),
        .init("Homebrew", .developerCache, "Library/Caches", "Homebrew"),
        .init("SwiftPM", .developerCache, "Library/Caches", "org.swift.swiftpm"),
        .init("pip", .developerCache, "Library/Caches", "pip"),
        .init("npm", .developerCache, ".npm", "_cacache"),
        .init("Edge", .browserCache, "Library/Caches", "com.microsoft.edgemac"),
        .init("Brave", .browserCache, "Library/Caches/BraveSoftware", "Brave-Browser"),
        .init("Yarn", .developerCache, "Library/Caches", "Yarn"),
        .init("uv（默认路径）", .developerCache, ".cache", "uv"),
        .init("VS Code", .developerCache, "Library/Application Support/Code", "Cache")
    ]

    public enum Scope: Equatable, Sendable { case mac, ai, selectedAI }

    public struct Progress: Equatable, Sendable {
        public let logicalBytes: UInt64
        public let path: String    // Fixed rule directory, never session or document names.
        public let ordinal: Int
        public let total: Int
    }
    public typealias ProgressSink = @Sendable (Progress) -> Void

    public static func scan(_ url: URL, scope: Scope = .selectedAI,
                            exclusions: CandidateExclusions = .init(), onProgress: ProgressSink? = nil) async throws -> [Item] {
        let worker = Task.detached(priority: .utility) {
            try scan(url, entryLimit: 20_000, scope: scope, exclusions: exclusions, onProgress: onProgress)
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    static func scan(_ url: URL, entryLimit: Int, scope: Scope = .selectedAI,
                     exclusions: CandidateExclusions = .init(), onProgress: ProgressSink? = nil) throws -> [Item] {
        // Resolve macOS aliases such as /var → /private/var before opening each
        // component without following links; descendants never resolve links.
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard url.isFileURL, let canonical = realpath(url.path, nil) else { throw ScanError.invalidRoot }
        defer { free(canonical) }
        let root = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
        var selectedInfo = stat()
        guard root.path != "/", lstat(url.path, &selectedInfo) == 0,
              selectedInfo.st_mode & S_IFMT == S_IFDIR else { throw ScanError.invalidRoot }
        var fd = Darwin.open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw ScanError.invalidRoot }
        defer { close(fd) }
        for component in root.pathComponents.dropFirst() {
            let next = openat(fd, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw ScanError.invalidRoot }
            close(fd); fd = next
        }
        var rootInfo = stat()
        guard fstat(fd, &rootInfo) == 0, rootInfo.st_ino == selectedInfo.st_ino,
              rootInfo.st_dev == selectedInfo.st_dev else { throw ScanError.invalidRoot }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(4))
        let selected = root.pathComponents.dropFirst()
        // Normal Mac scans share only explicit cache leaves with the AI inventory.
        // Sessions, installed versions and worktrees remain exclusive to AI review.
        let paths = (scope == .mac ? macRules + rules.filter { $0.category == .cache } : rules).map { rule in
            let full = rule.root.split(separator: "/").map(String.init) + [rule.leaf]
            let overlap = scope == .selectedAI ? ((0...min(selected.count, full.count)).reversed().first {
                selected.suffix($0).elementsEqual(full.prefix($0))
            } ?? 0) : 0
            return (rule, full, overlap)
        }
        let bestOverlap = paths.map { $0.2 }.max() ?? 0
        var budget = max(0, entryLimit)
        let active = paths.filter { part in
            guard part.2 == bestOverlap else { return false }
            let url = part.1.dropFirst(part.2).reduce(root) { $0.appendingPathComponent($1) }
            return !exclusions.overlapsProtectedPath(url)
        }
        var measured: UInt64 = 0
        return try active.enumerated().compactMap { index, part in
            let (rule, full, overlap) = part
            try Task.checkCancellation()
            let relative = full.dropFirst(overlap)
            let title = "\(rule.root)/\(rule.leaf)"
            let target = relative.reduce(root) { $0.appendingPathComponent($1) }
            func send(_ current: UInt64) {
                let (sum, overflow) = measured.addingReportingOverflow(current)
                onProgress?(.init(logicalBytes: overflow ? .max : sum, path: target.path, ordinal: index + 1, total: active.count))
            }
            send(0)
            func unavailable(_ reason: String) -> Item {
                Item(id: title, tool: rule.tool, path: target.path, category: rule.category, state: .unavailable, logicalBytes: nil, reason: reason)
            }
            var cursor = dup(fd)
            defer { if cursor >= 0 { close(cursor) } }
            guard cursor >= 0 else { return unavailable("无法读取目录") }
            for component in relative {
                let next = openat(cursor, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if next < 0 {
                    if errno == ENOENT { return nil }
                    return unavailable("无法读取，或目录为链接／非目录")
                }
                var opened = stat()
                guard fstat(next, &opened) == 0, opened.st_dev == rootInfo.st_dev else {
                    close(next)
                    return unavailable("跳过跨卷或无法核实的目录")
                }
                close(cursor); cursor = next
            }
            var info = stat()
            guard fstat(cursor, &info) == 0 else { return unavailable("目录元数据不可用") }
            var bytes: UInt64 = 0
            var reason: String?
            try walk(cursor, device: info.st_dev, depth: 0, deadline: deadline,
                     budget: &budget, bytes: &bytes, reason: &reason, tick: send)
            send(bytes)
            let (sum, overflow) = measured.addingReportingOverflow(bytes)
            measured = overflow ? .max : sum
            return Item(id: title, tool: rule.tool, path: target.path, category: rule.category, state: reason == nil ? .measured : .partial,
                        logicalBytes: bytes, reason: reason, scannedIdentity: .init(info))
        }
    }

    private static func walk(_ fd: Int32, device: dev_t, depth: Int, deadline: ContinuousClock.Instant,
                             budget: inout Int, bytes: inout UInt64, reason: inout String?, tick: (UInt64) -> Void) throws {
        try Task.checkCancellation()
        guard depth < 32, budget > 0, ContinuousClock().now < deadline else {
            reason = "已达读取上限，大小仅为下界"; return
        }
        let copy = dup(fd)
        guard copy >= 0 else { reason = "部分目录无法读取"; return }
        guard let dir = fdopendir(copy) else { close(copy); reason = "部分目录无法读取"; return }
        defer { closedir(dir) }
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = readdir(dir) else {
                if errno != 0 { reason = "部分目录无法读取" }
                return
            }
            try withUnsafePointer(to: &entry.pointee.d_name) { tuple in
                try tuple.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { name in
                    if name[0] == 46 && (name[1] == 0 || (name[1] == 46 && name[2] == 0)) { return }
                    guard budget > 0, ContinuousClock().now < deadline else { budget = 0; reason = "已达读取上限，大小仅为下界"; return }
                    budget -= 1
                    if budget.isMultiple(of: 256) { tick(bytes) }
                    var info = stat()
                    guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { reason = "部分条目元数据无法读取"; return }
                    switch info.st_mode & S_IFMT {
                    case S_IFREG:
                        let (sum, overflow) = bytes.addingReportingOverflow(UInt64(max(0, info.st_size)))
                        if overflow { bytes = .max; reason = "大小超过可表示范围" }
                        else { bytes = sum }
                    case S_IFDIR:
                        let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                        guard child >= 0 else { reason = "部分目录无法读取"; return }
                        defer { close(child) }
                        var opened = stat()
                        guard fstat(child, &opened) == 0, opened.st_dev == device,
                              opened.st_dev == info.st_dev, opened.st_ino == info.st_ino else { reason = "跳过跨卷或已变更的目录"; return }
                        try walk(child, device: device, depth: depth + 1, deadline: deadline, budget: &budget, bytes: &bytes, reason: &reason, tick: tick)
                    default:
                        reason = "跳过链接或特殊文件"
                    }
                }
            }
            if budget == 0 { reason = "已达读取上限，大小仅为下界"; return }
        }
    }
}
