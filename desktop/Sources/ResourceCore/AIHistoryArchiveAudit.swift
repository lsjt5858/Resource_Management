import Darwin
import Foundation

/// F122 · 工具本地历史存档只读盘点。
///
/// 只检查相对 `root`（生产为 home）的固定存档路径，已存在才列入结果：
/// - Claude Code：`.claude/history.jsonl`（输入历史）、`.claude/file-history`（文件历史版本目录）
/// - Codex：`.codex/history.jsonl`（历史记录）、`.codex/transcription-history.jsonl`（转录历史）、
///   `.codex/archived_sessions`（归档会话目录；已由会话审查覆盖不等于可删，仅作存档盘点）
///
/// 读取边界：
/// - 只读取目录项名称与 `lstat`/`fstatat(AT_SYMLINK_NOFOLLOW)` 元数据，绝不打开或读取文件内容；
/// - 任何层级的符号链接与特殊文件都不跟随：固定路径本身为链接时记入 `incomplete` 并跳过；
/// - 目录递归只统计普通文件逻辑大小；`lastModified` 取子目录树内普通文件的最新 mtime，
///   没有普通文件时回退为目录自身 mtime；
/// - 遇到符号链接、特殊文件、不可读目录/条目、深度上限（32 层）、全扫描共享条目上限或
///   整体时间预算时标记 `isPartial` 并保留已测下界，原因记入 `incomplete`；
/// - 全程只读，不删除、不修改任何文件，也不执行外部命令；诊断信息只使用相对路径。
public enum AIHistoryArchiveAudit {
    public struct Archive: Identifiable, Equatable, Sendable {
        /// 相对 root 的固定路径，同时作为稳定唯一 id。
        public let id: String
        public let tool: String
        public let label: String
        /// 相对 root 路径，不输出绝对宿主路径。
        public let path: String
        public let isDirectory: Bool
        /// 文件为 `st_size`；目录为普通文件逻辑大小下界；目录无法打开时为 nil。
        public let logicalBytes: UInt64?
        public let isPartial: Bool
        public let lastModified: Date?

        public init(
            id: String,
            tool: String,
            label: String,
            path: String,
            isDirectory: Bool,
            logicalBytes: UInt64?,
            isPartial: Bool,
            lastModified: Date?
        ) {
            self.id = id
            self.tool = tool
            self.label = label
            self.path = path
            self.isDirectory = isDirectory
            self.logicalBytes = logicalBytes
            self.isPartial = isPartial
            self.lastModified = lastModified
        }
    }

    public struct Report: Equatable, Sendable {
        /// 仅存在的固定存档路径，按固定顺序（Claude Code 然后 Codex，按声明路径顺序）返回。
        public let archives: [Archive]
        /// 检查过的固定路径数量：根目录可打开时，每个实际核验过的固定路径都计数
        /// （包括不存在、符号链接/特殊文件被跳过的情况）；根目录不存在/不是目录而不计数，
        /// 根目录不可读、为符号链接或时间预算在开始前耗尽时为 0；时间预算中途耗尽时只计
        /// 已开始核验的固定路径。
        public let checked: Int
        public let incomplete: [String]

        public init(archives: [Archive], checked: Int, incomplete: [String]) {
            self.archives = archives
            self.checked = checked
            self.incomplete = incomplete
        }
    }

    private struct Spec: Sendable {
        let tool: String
        let label: String
        let relativePath: String
        let components: [String]
    }

    private static let specs: [Spec] = [
        Spec(
            tool: "Claude Code",
            label: "Claude Code 输入历史",
            relativePath: ".claude/history.jsonl",
            components: [".claude", "history.jsonl"]
        ),
        Spec(
            tool: "Claude Code",
            label: "Claude Code 文件历史版本",
            relativePath: ".claude/file-history",
            components: [".claude", "file-history"]
        ),
        Spec(
            tool: "Codex",
            label: "Codex 历史记录",
            relativePath: ".codex/history.jsonl",
            components: [".codex", "history.jsonl"]
        ),
        Spec(
            tool: "Codex",
            label: "Codex 转录历史",
            relativePath: ".codex/transcription-history.jsonl",
            components: [".codex", "transcription-history.jsonl"]
        ),
        Spec(
            tool: "Codex",
            label: "Codex 归档会话",
            relativePath: ".codex/archived_sessions",
            components: [".codex", "archived_sessions"]
        )
    ]

    private static let maxDepth = 32
    private static let maxNotes = 64

    /// 生产只读盘点：root 为当前用户主目录。
    public static func local() -> Report {
        scan(root: FileManager.default.homeDirectoryForCurrentUser)
    }

    /// 只读盘点指定 root 下的固定存档路径。`deadlineSeconds` 为整体时间预算（秒），
    /// `entryLimit` 为所有目录递归共享的条目检查上限；两者耗尽都会标记不完整。
    public static func scan(
        root: URL,
        deadlineSeconds: Double = 4,
        entryLimit: Int = 20000
    ) -> Report {
        guard root.isFileURL else {
            return Report(archives: [], checked: 0, incomplete: ["根目录路径无效，未检查"])
        }
        let rootPath = root.standardizedFileURL.path
        var rootStatus = stat()
        if lstat(rootPath, &rootStatus) != 0 {
            let code = errno
            if code == ENOENT || code == ENOTDIR {
                return Report(archives: [], checked: 0, incomplete: [])
            }
            return Report(
                archives: [],
                checked: 0,
                incomplete: ["无法读取根目录（\(String(cString: strerror(code)))）"]
            )
        }
        let rootKind = rootStatus.st_mode & S_IFMT
        if rootKind == S_IFLNK {
            return Report(archives: [], checked: 0, incomplete: ["根目录为符号链接，未跟随"])
        }
        guard rootKind == S_IFDIR else {
            return Report(archives: [], checked: 0, incomplete: [])
        }
        let rootFD = open(rootPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if rootFD < 0 {
            let code = errno
            switch code {
            case ENOENT, ENOTDIR:
                return Report(archives: [], checked: 0, incomplete: [])
            case ELOOP:
                return Report(archives: [], checked: 0, incomplete: ["根目录为符号链接，未跟随"])
            default:
                return Report(
                    archives: [],
                    checked: 0,
                    incomplete: ["无法读取根目录（\(String(cString: strerror(code)))）"]
                )
            }
        }
        defer { close(rootFD) }

        let limit = max(entryLimit, 0)
        var state = ScanState(
            deadline: ProcessInfo.processInfo.systemUptime + max(deadlineSeconds, 0),
            deadlineSeconds: deadlineSeconds,
            entryLimit: limit,
            entriesRemaining: limit
        )
        var archives: [Archive] = []
        var checked = 0

        for spec in specs {
            if currentTaskCancelled() {
                state.note("检查已取消")
                state.stopped = true
                break
            }
            if ProcessInfo.processInfo.systemUptime >= state.deadline {
                state.note("超过时间预算（\(deadlineSeconds) 秒），已停止检查")
                state.stopped = true
                break
            }
            checked += 1
            if let archive = evaluate(spec, rootFD: rootFD, state: &state) {
                archives.append(archive)
            }
            if state.stopped { break }
        }

        return Report(archives: archives, checked: checked, incomplete: state.notes)
    }

    // MARK: - Fixed path resolution

    private struct ScanState {
        let deadline: TimeInterval
        let deadlineSeconds: Double
        let entryLimit: Int
        var entriesRemaining: Int
        var notes: [String] = []
        var stopped = false

        mutating func note(_ text: String) {
            guard notes.count < maxNotes, !notes.contains(text) else { return }
            notes.append(text)
        }
    }

    private static func evaluate(_ spec: Spec, rootFD: Int32, state: inout ScanState) -> Archive? {
        let components = spec.components
        guard let last = components.last, components.count >= 2 else { return nil }

        var currentFD = rootFD
        var ownedFD: Int32 = -1
        defer { if ownedFD >= 0 { close(ownedFD) } }
        var prefix = ""
        for component in components.dropLast() {
            prefix = prefix.isEmpty ? component : prefix + "/" + component
            let next = openat(
                currentFD, component,
                O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
            )
            if next < 0 {
                let code = errno
                switch code {
                case ENOENT:
                    // 固定路径不存在：静默跳过。
                    return nil
                case ENOTDIR:
                    // 中间项不是目录：若它是符号链接则记入不完整，否则按路径不存在跳过。
                    var componentStatus = stat()
                    if fstatat(currentFD, component, &componentStatus, AT_SYMLINK_NOFOLLOW) == 0,
                       (componentStatus.st_mode & S_IFMT) == S_IFLNK {
                        state.note("跳过符号链接：\(prefix)")
                    }
                    return nil
                case ELOOP:
                    state.note("跳过符号链接：\(prefix)")
                default:
                    state.note("无法读取目录（\(String(cString: strerror(code)))）：\(prefix)")
                }
                return nil
            }
            if ownedFD >= 0 { close(ownedFD) }
            ownedFD = next
            currentFD = next
        }

        var status = stat()
        if fstatat(currentFD, last, &status, AT_SYMLINK_NOFOLLOW) != 0 {
            let code = errno
            if code == ENOENT || code == ENOTDIR {
                return nil
            }
            state.note("无法读取条目元数据（\(String(cString: strerror(code)))）：\(spec.relativePath)")
            return nil
        }

        let kind = status.st_mode & S_IFMT
        let entryModified = date(from: status.st_mtimespec)
        switch kind {
        case S_IFLNK:
            state.note("跳过符号链接：\(spec.relativePath)")
            return nil
        case S_IFREG:
            let size = status.st_size > 0 ? UInt64(status.st_size) : 0
            return Archive(
                id: spec.relativePath,
                tool: spec.tool,
                label: spec.label,
                path: spec.relativePath,
                isDirectory: false,
                logicalBytes: size,
                isPartial: false,
                lastModified: entryModified
            )
        case S_IFDIR:
            return measureDirectory(
                spec: spec,
                last: last,
                parentFD: currentFD,
                directoryModified: entryModified,
                state: &state
            )
        default:
            state.note("跳过特殊文件：\(spec.relativePath)")
            return nil
        }
    }

    private static func measureDirectory(
        spec: Spec,
        last: String,
        parentFD: Int32,
        directoryModified: Date,
        state: inout ScanState
    ) -> Archive {
        let dirFD = openat(
            parentFD, last,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        )
        guard dirFD >= 0 else {
            let code = errno
            state.note("无法读取目录（\(String(cString: strerror(code)))）：\(spec.relativePath)")
            return Archive(
                id: spec.relativePath,
                tool: spec.tool,
                label: spec.label,
                path: spec.relativePath,
                isDirectory: true,
                logicalBytes: nil,
                isPartial: true,
                lastModified: directoryModified
            )
        }
        var opened = stat()
        guard fstat(dirFD, &opened) == 0, (opened.st_mode & S_IFMT) == S_IFDIR else {
            close(dirFD)
            state.note("无法读取目录元数据：\(spec.relativePath)")
            return Archive(
                id: spec.relativePath,
                tool: spec.tool,
                label: spec.label,
                path: spec.relativePath,
                isDirectory: true,
                logicalBytes: nil,
                isPartial: true,
                lastModified: directoryModified
            )
        }
        guard let stream = fdopendir(dirFD) else {
            close(dirFD)
            state.note("无法读取目录：\(spec.relativePath)")
            return Archive(
                id: spec.relativePath,
                tool: spec.tool,
                label: spec.label,
                path: spec.relativePath,
                isDirectory: true,
                logicalBytes: nil,
                isPartial: true,
                lastModified: directoryModified
            )
        }

        var measurement = DirectoryMeasurement()
        let outcome = walk(
            directory: stream,
            path: spec.relativePath,
            depth: 0,
            state: &state,
            measurement: &measurement
        )
        closedir(stream)
        if outcome == .deadline || outcome == .cancelled {
            state.stopped = true
        }
        return Archive(
            id: spec.relativePath,
            tool: spec.tool,
            label: spec.label,
            path: spec.relativePath,
            isDirectory: true,
            logicalBytes: measurement.bytes,
            isPartial: measurement.partial || outcome != .completed,
            lastModified: measurement.latestFileModified ?? directoryModified
        )
    }

    // MARK: - Bounded metadata-only directory walk

    private struct DirectoryMeasurement {
        var bytes: UInt64 = 0
        var latestFileModified: Date?
        var partial = false

        mutating func addFile(size: Int64, modified: Date) {
            let value = size > 0 ? UInt64(size) : 0
            let (sum, overflow) = bytes.addingReportingOverflow(value)
            if overflow {
                bytes = .max
                partial = true
            } else {
                bytes = sum
            }
            if let latestFileModified {
                if modified > latestFileModified { self.latestFileModified = modified }
            } else {
                latestFileModified = modified
            }
        }
    }

    private enum WalkOutcome {
        case completed
        case limit
        case deadline
        case cancelled
    }

    private static func walk(
        directory stream: UnsafeMutablePointer<DIR>,
        path: String,
        depth: Int,
        state: inout ScanState,
        measurement: inout DirectoryMeasurement
    ) -> WalkOutcome {
        let fd = Darwin.dirfd(stream)
        while true {
            if currentTaskCancelled() {
                measurement.partial = true
                state.note("检查已取消")
                return .cancelled
            }
            if ProcessInfo.processInfo.systemUptime >= state.deadline {
                measurement.partial = true
                state.note("超过时间预算（\(state.deadlineSeconds) 秒），大小统计不完整：\(path)")
                return .deadline
            }
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 {
                    measurement.partial = true
                    state.note("读取目录失败（\(String(cString: strerror(errno)))）：\(path)")
                }
                return .completed
            }
            let name = entryName(entry)
            if name == "." || name == ".." { continue }
            let itemPath = childPath(path, name)

            if state.entriesRemaining <= 0 {
                measurement.partial = true
                state.note("超过条目上限（\(state.entryLimit)），大小统计不完整：\(path)")
                return .limit
            }
            state.entriesRemaining -= 1

            var status = stat()
            guard fstatat(fd, name, &status, AT_SYMLINK_NOFOLLOW) == 0 else {
                measurement.partial = true
                state.note("无法读取条目元数据：\(itemPath)")
                continue
            }
            switch status.st_mode & S_IFMT {
            case S_IFLNK:
                // 不读取链接目标，也不计入其大小；当前目录大小只是已测下界。
                measurement.partial = true
                state.note("跳过符号链接：\(itemPath)")
            case S_IFDIR:
                if depth >= maxDepth {
                    measurement.partial = true
                    state.note("超过目录深度上限（\(maxDepth) 层）：\(itemPath)")
                    continue
                }
                let childFD = openat(
                    fd, name,
                    O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
                )
                guard childFD >= 0 else {
                    measurement.partial = true
                    let code = errno
                    if code == ELOOP {
                        state.note("跳过符号链接：\(itemPath)")
                    } else {
                        state.note("无法读取目录（\(String(cString: strerror(code)))）：\(itemPath)")
                    }
                    continue
                }
                var opened = stat()
                guard fstat(childFD, &opened) == 0,
                      opened.st_dev == status.st_dev,
                      opened.st_ino == status.st_ino else {
                    close(childFD)
                    measurement.partial = true
                    state.note("跳过已变更的目录：\(itemPath)")
                    continue
                }
                guard let childStream = fdopendir(childFD) else {
                    close(childFD)
                    measurement.partial = true
                    state.note("无法读取目录：\(itemPath)")
                    continue
                }
                let outcome = walk(
                    directory: childStream,
                    path: itemPath,
                    depth: depth + 1,
                    state: &state,
                    measurement: &measurement
                )
                closedir(childStream)
                switch outcome {
                case .completed:
                    continue
                case .limit:
                    return .limit
                case .deadline:
                    return .deadline
                case .cancelled:
                    return .cancelled
                }
            case S_IFREG:
                measurement.addFile(size: status.st_size, modified: date(from: status.st_mtimespec))
            default:
                measurement.partial = true
                state.note("跳过特殊文件：\(itemPath)")
            }
        }
    }

    // MARK: - Helpers

    private static func currentTaskCancelled() -> Bool {
        withUnsafeCurrentTask { $0?.isCancelled ?? false }
    }

    private static func entryName(_ entry: UnsafeMutablePointer<dirent>) -> String {
        withUnsafePointer(to: &entry.pointee.d_name) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { name in
                String(cString: name)
            }
        }
    }

    private static func date(from time: timespec) -> Date {
        Date(
            timeIntervalSince1970:
                TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1_000_000_000
        )
    }

    private static func childPath(_ parent: String, _ name: String) -> String {
        parent.hasSuffix("/") ? parent + name : parent + "/" + name
    }
}
