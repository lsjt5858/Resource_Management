import Darwin
import Foundation

/// F134: read-only inventory of managed AI tool version directories.
///
/// Boundaries:
/// - Only the fixed version roots below the injected home root are inspected;
///   a missing, symlinked, or unreadable root is skipped rather than followed.
/// - Only direct regular-file/directory children of a version root become
///   entries. Symlinks and special files are skipped and reported in
///   `incomplete`.
/// - Logical sizes use metadata-only directory traversal (`openat` with
///   `O_NOFOLLOW`); file contents are never read. Links, unreadable entries,
///   limits, or the deadline make that entry's `logicalBytes` nil instead of
///   returning a partial number.
/// - The active version is resolved only from an explicit command symlink whose
///   lexically normalized target stays under the version root and exists there.
///   A missing, non-symlink, unreadable, escaped, or dangling active path never
///   marks any entry as an old-version candidate.
/// - Nothing is deleted, no process is inspected or stopped, and no command runs.
public enum AIAgentVersionsAudit {
    public enum ActiveState: String, Sendable, Equatable {
        case verified
        case activeLinkMissing
        case unresolved
        case versionsRootMissing
    }

    public struct Entry: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let logicalBytes: UInt64?
        public let lastModified: Date?
        public let isActive: Bool
        public let isKeptNewest: Bool
        public let isOldCandidate: Bool

        public init(
            id: String,
            name: String,
            logicalBytes: UInt64?,
            lastModified: Date?,
            isActive: Bool,
            isKeptNewest: Bool,
            isOldCandidate: Bool
        ) {
            self.id = id
            self.name = name
            self.logicalBytes = logicalBytes
            self.lastModified = lastModified
            self.isActive = isActive
            self.isKeptNewest = isKeptNewest
            self.isOldCandidate = isOldCandidate
        }
    }

    public struct ToolReport: Identifiable, Equatable, Sendable {
        public let id: String
        public let tool: String
        public let versionsRoot: String
        public let activeState: ActiveState
        public let activeVersion: String?
        public let activeReason: String?
        public let entries: [Entry]
        public let incomplete: [String]

        public init(
            id: String,
            tool: String,
            versionsRoot: String,
            activeState: ActiveState,
            activeVersion: String?,
            activeReason: String?,
            entries: [Entry],
            incomplete: [String]
        ) {
            self.id = id
            self.tool = tool
            self.versionsRoot = versionsRoot
            self.activeState = activeState
            self.activeVersion = activeVersion
            self.activeReason = activeReason
            self.entries = entries
            self.incomplete = incomplete
        }
    }

    public struct Report: Equatable, Sendable {
        public let tools: [ToolReport]

        public init(tools: [ToolReport]) {
            self.tools = tools
        }
    }

    private struct ToolSpec {
        let id: String
        let tool: String
        let versionsRoot: String
        let activePath: String
    }

    private struct RawEntry {
        let name: String
        let status: stat
    }

    private struct ActiveResolution {
        let state: ActiveState
        let version: String?
        let reason: String?

        static func verified(_ version: String) -> ActiveResolution {
            .init(state: .verified, version: version, reason: nil)
        }

        static func missing(_ reason: String) -> ActiveResolution {
            .init(state: .activeLinkMissing, version: nil, reason: reason)
        }

        static func unresolved(_ reason: String) -> ActiveResolution {
            .init(state: .unresolved, version: nil, reason: reason)
        }
    }

    private enum OpenFailure {
        case missing
        case symlink
        case notDirectory
        case unreadable
    }

    private enum SizeOutcome {
        case bytes(UInt64)
        case failed(String)
    }

    private enum TargetCheck {
        case exists
        case missing
        case symlink
        case unavailable
    }

    private static let specs: [ToolSpec] = [
        .init(
            id: "claude",
            tool: "Claude Code",
            versionsRoot: ".local/share/claude/versions",
            activePath: ".local/bin/claude"
        ),
        .init(
            id: "cursor-agent",
            tool: "Cursor Agent",
            versionsRoot: ".local/share/cursor-agent/versions",
            activePath: ".local/bin/cursor-agent"
        ),
        .init(
            id: "cursor-agent-worker",
            tool: "Cursor Agent（桌面内置）",
            versionsRoot: "Library/Application Support/Cursor/User/globalStorage/anysphere.cursor-agent-worker/agent-cli/.local/share/cursor-agent/versions",
            activePath: "Library/Application Support/Cursor/User/globalStorage/anysphere.cursor-agent-worker/agent-cli/.local/bin/cursor-agent"
        ),
        .init(
            id: "copilot",
            tool: "GitHub Copilot CLI",
            versionsRoot: ".copilot/pkg/universal",
            activePath: ".local/bin/copilot"
        )
    ]

    private static let maxRootEntries = 256
    private static let maxNestedEntries = 20_000
    private static let maxDepth = 16
    private static let wallClockBudget: TimeInterval = 4

    public static func local(keepPrevious: Int = 1, now: Date = Date()) -> Report {
        audit(root: FileManager.default.homeDirectoryForCurrentUser, keepPrevious: keepPrevious, now: now)
    }

    public static func audit(root: URL, keepPrevious: Int = 1, now: Date = Date()) -> Report {
        guard root.isFileURL else { return Report(tools: []) }
        // Keep the caller-facing root spelling for lexical containment checks;
        // components below it are opened one by one with O_NOFOLLOW.
        var rootPath = root.standardizedFileURL.path
        while rootPath.count > 1 && rootPath.hasSuffix("/") { rootPath.removeLast() }
        guard rootPath.hasPrefix("/") else { return Report(tools: []) }

        let rootFD = open(rootPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else { return Report(tools: []) }
        defer { close(rootFD) }

        let deadline = ProcessInfo.processInfo.systemUptime + wallClockBudget
        let keep = max(0, keepPrevious)
        var reports: [ToolReport] = []
        for spec in specs {
            if let report = auditTool(
                spec,
                rootPath: rootPath,
                rootFD: rootFD,
                keepPrevious: keep,
                deadline: deadline
            ) {
                reports.append(report)
            }
        }
        return Report(tools: reports)
    }

    private static func auditTool(
        _ spec: ToolSpec,
        rootPath: String,
        rootFD: Int32,
        keepPrevious: Int,
        deadline: Double
    ) -> ToolReport? {
        let versionsComponents = spec.versionsRoot.split(separator: "/").map(String.init)
        let openedRoot = openRelativeDirectory(parent: rootFD, components: versionsComponents)
        guard let versionsFD = openedRoot.fd else { return nil }
        defer { close(versionsFD) }

        var incomplete: [String] = []
        let active = resolveActive(
            spec: spec,
            rootPath: rootPath,
            rootFD: rootFD,
            versionsRootComponents: versionsComponents,
            versionsFD: versionsFD
        )
        var budget = maxNestedEntries
        let rawEntries = listVersionEntries(fd: versionsFD, deadline: deadline, incomplete: &incomplete)
        let sorted = rawEntries.sorted { lhs, rhs in
            let left = modificationDate(of: lhs.status)
            let right = modificationDate(of: rhs.status)
            if left != right { return left > right }
            return lhs.name < rhs.name
        }

        let entries: [Entry] = sorted.enumerated().map { index, raw in
            let modified = modificationDate(of: raw.status)
            let kind = raw.status.st_mode & S_IFMT
            let bytes: UInt64?
            if kind == S_IFREG {
                if ProcessInfo.processInfo.systemUptime >= deadline {
                    bytes = nil
                    incomplete.append("\(raw.name)：读取超时，大小未计")
                } else {
                    bytes = UInt64(max(0, raw.status.st_size))
                }
            } else {
                let childFD = openat(versionsFD, raw.name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if childFD < 0 {
                    bytes = nil
                    incomplete.append("\(raw.name)：版本目录无法打开，大小未计")
                } else {
                    var opened = stat()
                    if fstat(childFD, &opened) != 0
                        || opened.st_dev != raw.status.st_dev
                        || opened.st_ino != raw.status.st_ino {
                        bytes = nil
                        incomplete.append("\(raw.name)：版本目录已变更，大小未计")
                    } else {
                        switch directorySize(
                            fd: childFD,
                            device: opened.st_dev,
                            depth: 0,
                            deadline: deadline,
                            budget: &budget
                        ) {
                        case .bytes(let value):
                            bytes = value
                        case .failed(let reason):
                            bytes = nil
                            incomplete.append("\(raw.name)：\(reason)")
                        }
                    }
                    close(childFD)
                }
            }

            let isKept = index < keepPrevious
            let isActive = active.state == .verified && raw.name == active.version
            let isOld = active.state == .verified && !isActive && !isKept
            return Entry(
                id: raw.name,
                name: raw.name,
                logicalBytes: bytes,
                lastModified: modified,
                isActive: isActive,
                isKeptNewest: isKept,
                isOldCandidate: isOld
            )
        }

        return ToolReport(
            id: spec.id,
            tool: spec.tool,
            versionsRoot: spec.versionsRoot,
            activeState: active.state,
            activeVersion: active.version,
            activeReason: active.reason,
            entries: entries,
            incomplete: incomplete
        )
    }

    private static func listVersionEntries(
        fd: Int32,
        deadline: Double,
        incomplete: inout [String]
    ) -> [RawEntry] {
        guard ProcessInfo.processInfo.systemUptime < deadline else {
            incomplete.append("读取超时")
            return []
        }
        let copy = fcntl(fd, F_DUPFD_CLOEXEC, 0)
        guard copy >= 0 else {
            incomplete.append("无法枚举版本目录")
            return []
        }
        guard let stream = fdopendir(copy) else {
            close(copy)
            incomplete.append("无法枚举版本目录")
            return []
        }
        defer { closedir(stream) }

        var names: [String] = []
        while true {
            if ProcessInfo.processInfo.systemUptime >= deadline {
                incomplete.append("读取超时")
                break
            }
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { incomplete.append("版本目录读取中断") }
                break
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
                    String(validatingCString: $0)
                }
            }
            guard let name else {
                incomplete.append("跳过无法解码的条目名")
                continue
            }
            if name == "." || name == ".." { continue }
            if names.count >= maxRootEntries {
                incomplete.append("版本目录条目数达上限")
                break
            }
            names.append(name)
        }

        names.sort()
        var result: [RawEntry] = []
        for name in names {
            var info = stat()
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                incomplete.append("\(name)：无法读取条目元数据")
                continue
            }
            let kind = info.st_mode & S_IFMT
            if kind == S_IFLNK {
                incomplete.append("跳过符号链接条目：\(name)")
                continue
            }
            guard kind == S_IFDIR || kind == S_IFREG else {
                incomplete.append("跳过特殊文件条目：\(name)")
                continue
            }
            result.append(RawEntry(name: name, status: info))
        }
        return result
    }

    private static func directorySize(
        fd: Int32,
        device: dev_t,
        depth: Int,
        deadline: Double,
        budget: inout Int
    ) -> SizeOutcome {
        guard depth < maxDepth else { return .failed("目录层级过深，大小未计") }
        let copy = fcntl(fd, F_DUPFD_CLOEXEC, 0)
        guard copy >= 0 else { return .failed("目录无法读取，大小未计") }
        guard let stream = fdopendir(copy) else {
            close(copy)
            return .failed("目录无法读取，大小未计")
        }
        defer { closedir(stream) }

        var total: UInt64 = 0
        while true {
            if ProcessInfo.processInfo.systemUptime >= deadline {
                return .failed("读取超时，大小未计")
            }
            if budget <= 0 { return .failed("条目数达上限，大小未计") }
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { return .failed("目录读取中断，大小未计") }
                return .bytes(total)
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
                    String(validatingCString: $0)
                }
            }
            guard let name else { return .failed("条目名无法解码，大小未计") }
            if name == "." || name == ".." { continue }
            budget -= 1

            var info = stat()
            guard fstatat(Darwin.dirfd(stream), name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                return .failed("条目元数据不可读，大小未计")
            }
            switch info.st_mode & S_IFMT {
            case S_IFREG:
                let (sum, overflow) = total.addingReportingOverflow(UInt64(max(0, info.st_size)))
                if overflow { return .failed("大小超出可表示范围") }
                total = sum
            case S_IFDIR:
                let child = openat(
                    Darwin.dirfd(stream),
                    name,
                    O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
                )
                guard child >= 0 else { return .failed("子目录无法读取，大小未计") }
                var opened = stat()
                guard fstat(child, &opened) == 0,
                      opened.st_dev == device,
                      opened.st_dev == info.st_dev,
                      opened.st_ino == info.st_ino else {
                    close(child)
                    return .failed("子目录已变更，大小未计")
                }
                let outcome = directorySize(
                    fd: child,
                    device: device,
                    depth: depth + 1,
                    deadline: deadline,
                    budget: &budget
                )
                close(child)
                switch outcome {
                case .failed(let reason):
                    return .failed(reason)
                case .bytes(let childBytes):
                    let (sum, overflow) = total.addingReportingOverflow(childBytes)
                    if overflow { return .failed("大小超出可表示范围") }
                    total = sum
                }
            default:
                return .failed("包含符号链接或特殊文件，大小未计")
            }
        }
    }

    private static func resolveActive(
        spec: ToolSpec,
        rootPath: String,
        rootFD: Int32,
        versionsRootComponents: [String],
        versionsFD: Int32
    ) -> ActiveResolution {
        let components = spec.activePath.split(separator: "/").map(String.init)
        guard let leaf = components.last, !leaf.isEmpty else {
            return .unresolved("活动命令路径无效")
        }
        let parentComponents = Array(components.dropLast())
        let parent = openRelativeDirectory(parent: rootFD, components: parentComponents)
        guard let parentFD = parent.fd else {
            switch parent.failure {
            case .missing, .notDirectory:
                return .missing("未找到活动命令链接")
            case .symlink:
                return .unresolved("活动命令所在路径包含符号链接，无法核验")
            default:
                return .unresolved("活动命令所在目录无法读取")
            }
        }
        defer { close(parentFD) }

        var linkStatus = stat()
        guard fstatat(parentFD, leaf, &linkStatus, AT_SYMLINK_NOFOLLOW) == 0 else {
            let code = errno
            if code == ENOENT || code == ENOTDIR {
                return .missing("未找到活动命令链接")
            }
            return .unresolved("无法读取活动命令链接状态")
        }
        guard (linkStatus.st_mode & S_IFMT) == S_IFLNK else {
            return .missing("活动命令不是符号链接")
        }

        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let length = readlinkat(parentFD, leaf, &buffer, Int(PATH_MAX))
        guard length > 0, length < Int(PATH_MAX) else {
            return .unresolved("无法读取活动命令链接目标")
        }
        let bytes = buffer.prefix(length).map { UInt8(bitPattern: $0) }
        guard let target = String(bytes: bytes, encoding: .utf8),
              !target.isEmpty,
              !target.contains("\0") else {
            return .unresolved("活动命令链接目标无法解析")
        }

        let parentPath: String
        if parentComponents.isEmpty {
            parentPath = rootPath
        } else {
            parentPath = join(rootPath, parentComponents.joined(separator: "/"))
        }
        let resolved = normalize(target: target, baseDirectory: parentPath)
        let versionsRootPath = join(rootPath, versionsRootComponents.joined(separator: "/"))
        let prefix = versionsRootPath.hasSuffix("/") ? versionsRootPath : versionsRootPath + "/"
        guard resolved.hasPrefix(prefix) else {
            return .unresolved("活动命令指向版本目录之外")
        }
        let remainder = String(resolved.dropFirst(prefix.count))
        let parts = remainder.split(separator: "/").map(String.init)
        guard let first = parts.first, !first.isEmpty else {
            return .unresolved("活动命令未指向具体版本")
        }

        switch verifyTarget(components: parts, under: versionsFD) {
        case .exists:
            return .verified(first)
        case .missing:
            return .unresolved("活动命令指向的目标不存在")
        case .symlink:
            return .unresolved("活动命令目标路径包含符号链接，无法核验")
        case .unavailable:
            return .unresolved("活动命令目标无法核验")
        }
    }

    private static func verifyTarget(components: [String], under baseFD: Int32) -> TargetCheck {
        guard !components.isEmpty else { return .missing }
        var current = baseFD
        var owned = false
        defer { if owned { close(current) } }

        for component in components.dropLast() {
            var info = stat()
            guard fstatat(current, component, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                let code = errno
                return (code == ENOENT || code == ENOTDIR) ? .missing : .unavailable
            }
            let kind = info.st_mode & S_IFMT
            if kind == S_IFLNK { return .symlink }
            if kind != S_IFDIR { return .missing }
            let next = openat(current, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else {
                let code = errno
                if code == ENOENT { return .missing }
                return code == ELOOP ? .symlink : .unavailable
            }
            var opened = stat()
            if fstat(next, &opened) != 0
                || opened.st_dev != info.st_dev
                || opened.st_ino != info.st_ino {
                close(next)
                return .unavailable
            }
            if owned { close(current) }
            current = next
            owned = true
        }

        guard let last = components.last else { return .missing }
        var info = stat()
        if fstatat(current, last, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            return .exists
        }
        let code = errno
        return (code == ENOENT || code == ENOTDIR) ? .missing : .unavailable
    }

    private static func openRelativeDirectory(
        parent: Int32,
        components: [String]
    ) -> (fd: Int32?, failure: OpenFailure?) {
        var current = parent
        var owned = false
        for component in components {
            var info = stat()
            guard fstatat(current, component, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                let code = errno
                if owned { close(current) }
                return (nil, code == ENOENT ? .missing : .unreadable)
            }
            let kind = info.st_mode & S_IFMT
            if kind == S_IFLNK {
                if owned { close(current) }
                return (nil, .symlink)
            }
            if kind != S_IFDIR {
                if owned { close(current) }
                return (nil, .notDirectory)
            }
            let next = openat(current, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else {
                let code = errno
                if owned { close(current) }
                return (nil, code == ENOENT ? .missing : .unreadable)
            }
            if owned { close(current) }
            current = next
            owned = true
        }
        if !owned {
            let copy = fcntl(parent, F_DUPFD_CLOEXEC, 0)
            return copy >= 0 ? (copy, nil) : (nil, .unreadable)
        }
        return (current, nil)
    }

    private static func normalize(target: String, baseDirectory: String) -> String {
        var parts: [String] = []
        if !target.hasPrefix("/") {
            parts = baseDirectory.split(separator: "/").map(String.init)
        }
        for part in target.split(separator: "/") {
            if part == "." { continue }
            if part == ".." {
                if !parts.isEmpty { parts.removeLast() }
            } else {
                parts.append(String(part))
            }
        }
        return "/" + parts.joined(separator: "/")
    }

    private static func join(_ base: String, _ relative: String) -> String {
        if base == "/" { return "/" + relative }
        return base + "/" + relative
    }

    private static func modificationDate(of status: stat) -> Date {
        Date(
            timeIntervalSince1970: Double(status.st_mtimespec.tv_sec)
                + Double(status.st_mtimespec.tv_nsec) / 1_000_000_000
        )
    }
}
