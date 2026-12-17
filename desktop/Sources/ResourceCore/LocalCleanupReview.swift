import Darwin
import Foundation

/// F006 · 废纸篓占用只读审查。
///
/// 只统计两个固定来源（用户废纸篓与可识别的 iCloud 云盘废纸篓）的元数据：
/// - 不清空、不删除、不移动、不修改任何项目，也不读取普通文件内容；
/// - `lstat` / `fstatat(AT_SYMLINK_NOFOLLOW)` / `O_NOFOLLOW`：绝不跟随符号链接，
///   也不 `stat` 链接目标；
/// - `itemCount` 是直属顶层项目数（含隐藏项、符号链接、特殊文件；不含 `.` 与 `..`）；
/// - `logicalBytes` 是递归普通文件 `st_size` 合计，不压缩估算，溢出饱和；
///   遇到符号链接、特殊文件、不可读项目、目录深度/条目/时间上限时为已测下界，
///   并在 `incomplete` 记录来源与原因（不记录废纸篓内文件名或内容）；
/// - 来源不存在不是错误：`exists=false`、`logicalBytes=nil`、`isPartial=false`；
///   来源路径本身是符号链接或非目录时不跟随，`exists=false`、`isPartial=true`；
/// - `lastModified` 取直属子项自身（不跟随链接）的最新 mtime。
public enum TrashReviewAudit {
    public struct Source: Identifiable, Equatable, Sendable {
        /// 固定来源标识：`user-trash` / `icloud-trash`。
        public let id: String
        public let label: String
        /// 来源绝对路径（位于扫描 root 下）。
        public let path: String
        public let exists: Bool
        /// 直属顶层项目数量；达到上限时可能只是已读取下界。
        public let itemCount: Int
        /// 递归普通文件逻辑大小合计；目录未打开或不存在时为 nil，部分统计时为下界。
        public let logicalBytes: UInt64?
        public let isPartial: Bool
        /// 直属子项中最新修改时间（不跟随链接）；目录为空或不存在时为 nil。
        public let lastModified: Date?

        public init(
            id: String,
            label: String,
            path: String,
            exists: Bool,
            itemCount: Int,
            logicalBytes: UInt64?,
            isPartial: Bool,
            lastModified: Date?
        ) {
            self.id = id
            self.label = label
            self.path = path
            self.exists = exists
            self.itemCount = itemCount
            self.logicalBytes = logicalBytes
            self.isPartial = isPartial
            self.lastModified = lastModified
        }
    }

    public struct Report: Equatable, Sendable {
        /// 固定顺序：用户废纸篓在前，iCloud 云盘废纸篓在后。
        public let sources: [Source]
        /// 来源标签 + 简短原因；不包含废纸篓内文件名或文件内容。
        public let incomplete: [String]

        public init(sources: [Source], incomplete: [String]) {
            self.sources = sources
            self.incomplete = incomplete
        }
    }

    private struct Spec {
        let id: String
        let label: String
        let components: [String]
    }

    private static let specs: [Spec] = [
        Spec(id: "user-trash", label: "用户废纸篓", components: [".Trash"]),
        Spec(
            id: "icloud-trash",
            label: "iCloud 云盘废纸篓",
            components: ["Library", "Mobile Documents", "com~apple~CloudDocs", ".Trash"]
        )
    ]

    private static let maxDepth = 64

    /// 生产只读扫描：root = 当前用户主目录。
    public static func local() -> Report {
        scan(root: FileManager.default.homeDirectoryForCurrentUser)
    }

    /// 只读扫描 root 下两个固定废纸篓来源。`entryLimit` 与 `deadlineSeconds`
    /// 按来源分别计数/共享整体墙钟预算；超限保留已测下界并标记部分。
    public static func scan(root: URL, deadlineSeconds: Double = 4, entryLimit: Int = 20000) -> Report {
        let rootURL = root.standardizedFileURL
        let budgetSeconds = max(deadlineSeconds, 0)
        let deadline = ProcessInfo.processInfo.systemUptime + budgetSeconds
        let perSourceEntryLimit = max(entryLimit, 0)
        var sources: [Source] = []
        var incomplete: [String] = []

        for spec in specs {
            var url = rootURL
            for component in spec.components {
                url = url.appendingPathComponent(component, isDirectory: true)
            }
            let source = scanSource(
                spec: spec,
                path: url.path,
                deadline: deadline,
                deadlineSeconds: budgetSeconds,
                entryLimit: perSourceEntryLimit,
                incomplete: &incomplete
            )
            sources.append(source)
        }
        return Report(sources: sources, incomplete: incomplete)
    }

    private struct SourceCounters {
        var links = 0
        var special = 0
        var unreadableEntries = 0
        var unreadableDirectories = 0
        var readFailures = 0
        var depthLimited = 0
        var overflow = false
        var hitEntryLimit = false
        var hitDeadline = false

        var isPartial: Bool {
            links > 0 || special > 0 || unreadableEntries > 0 || unreadableDirectories > 0
                || readFailures > 0 || depthLimited > 0 || overflow || hitEntryLimit || hitDeadline
        }
    }

    private static func scanSource(
        spec: Spec,
        path: String,
        deadline: TimeInterval,
        deadlineSeconds: Double,
        entryLimit: Int,
        incomplete: inout [String]
    ) -> Source {
        var status = stat()
        guard lstat(path, &status) == 0 else {
            let code = errno
            if code == ENOENT || code == ENOTDIR {
                // 来源不存在：不作为错误，与空废纸篓区分。
                return Source(
                    id: spec.id, label: spec.label, path: path,
                    exists: false, itemCount: 0, logicalBytes: nil,
                    isPartial: false, lastModified: nil
                )
            }
            incomplete.append("\(spec.label)：无法读取路径信息（\(reason(code))）")
            return Source(
                id: spec.id, label: spec.label, path: path,
                exists: false, itemCount: 0, logicalBytes: nil,
                isPartial: true, lastModified: nil
            )
        }

        let type = status.st_mode & S_IFMT
        if type == S_IFLNK {
            // 来源路径本身是符号链接：不跟随，也不读取链接目标。
            incomplete.append("\(spec.label)：路径为符号链接，未跟随")
            return Source(
                id: spec.id, label: spec.label, path: path,
                exists: false, itemCount: 0, logicalBytes: nil,
                isPartial: true, lastModified: nil
            )
        }
        guard type == S_IFDIR else {
            incomplete.append("\(spec.label)：路径不是目录")
            return Source(
                id: spec.id, label: spec.label, path: path,
                exists: false, itemCount: 0, logicalBytes: nil,
                isPartial: true, lastModified: nil
            )
        }

        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            let code = errno
            let detail = code == ELOOP ? "路径为符号链接，未跟随" : "无法读取目录（\(reason(code))）"
            incomplete.append("\(spec.label)：\(detail)")
            return Source(
                id: spec.id, label: spec.label, path: path,
                exists: true, itemCount: 0, logicalBytes: nil,
                isPartial: true, lastModified: nil
            )
        }
        guard let stream = fdopendir(fd) else {
            close(fd)
            incomplete.append("\(spec.label)：无法读取目录")
            return Source(
                id: spec.id, label: spec.label, path: path,
                exists: true, itemCount: 0, logicalBytes: nil,
                isPartial: true, lastModified: nil
            )
        }
        defer { closedir(stream) }

        var counters = SourceCounters()
        var remaining = entryLimit
        var itemCount = 0
        var latest: Date?
        var total: UInt64 = 0

        _ = walk(
            directory: stream,
            depth: 0,
            isTopLevel: true,
            remaining: &remaining,
            itemCount: &itemCount,
            latest: &latest,
            total: &total,
            counters: &counters,
            deadline: deadline
        )

        if counters.links > 0 {
            incomplete.append("\(spec.label)：跳过 \(counters.links) 个符号链接（未跟随）")
        }
        if counters.special > 0 {
            incomplete.append("\(spec.label)：跳过 \(counters.special) 个特殊文件")
        }
        if counters.unreadableEntries > 0 {
            incomplete.append("\(spec.label)：跳过 \(counters.unreadableEntries) 个无法读取的项目")
        }
        if counters.unreadableDirectories > 0 {
            incomplete.append("\(spec.label)：\(counters.unreadableDirectories) 个目录无法读取")
        }
        if counters.readFailures > 0 {
            incomplete.append("\(spec.label)：\(counters.readFailures) 个目录读取失败")
        }
        if counters.depthLimited > 0 {
            incomplete.append("\(spec.label)：超过目录深度上限（\(maxDepth) 层），部分内容未统计")
        }
        if counters.overflow {
            incomplete.append("\(spec.label)：大小合计超出可表示范围，已按上限饱和")
        }
        if counters.hitEntryLimit {
            incomplete.append("\(spec.label)：超过条目上限（\(entryLimit)），仅统计已读取部分")
        }
        if counters.hitDeadline {
            incomplete.append("\(spec.label)：超过时间预算（\(deadlineSeconds) 秒），仅统计已读取部分")
        }

        return Source(
            id: spec.id,
            label: spec.label,
            path: path,
            exists: true,
            itemCount: itemCount,
            logicalBytes: total,
            isPartial: counters.isPartial,
            lastModified: latest
        )
    }

    /// 返回 true 表示命中整体时间预算或条目上限，停止该来源的后续遍历。
    private static func walk(
        directory stream: UnsafeMutablePointer<DIR>,
        depth: Int,
        isTopLevel: Bool,
        remaining: inout Int,
        itemCount: inout Int,
        latest: inout Date?,
        total: inout UInt64,
        counters: inout SourceCounters,
        deadline: TimeInterval
    ) -> Bool {
        let fd = Darwin.dirfd(stream)
        while true {
            if ProcessInfo.processInfo.systemUptime >= deadline {
                counters.hitDeadline = true
                return true
            }
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 {
                    counters.readFailures += 1
                }
                return false
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<dirent>.size) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." { continue }

            if remaining <= 0 {
                counters.hitEntryLimit = true
                return true
            }
            remaining -= 1
            if isTopLevel { itemCount += 1 }

            var status = stat()
            guard fstatat(fd, name, &status, AT_SYMLINK_NOFOLLOW) == 0 else {
                counters.unreadableEntries += 1
                continue
            }
            if isTopLevel {
                let modified = date(from: status.st_mtimespec)
                if let current = latest {
                    if modified > current { latest = modified }
                } else {
                    latest = modified
                }
            }

            switch status.st_mode & S_IFMT {
            case S_IFLNK:
                // 不跟随链接、不读取目标元数据。
                counters.links += 1
            case S_IFREG:
                // 不读取文件内容；权限位全关的普通文件按不可读跳过，大小只是下界。
                if status.st_mode & (S_IRUSR | S_IRGRP | S_IROTH) == 0 {
                    counters.unreadableEntries += 1
                } else if status.st_size > 0 {
                    addSaturated(UInt64(status.st_size), to: &total, overflow: &counters.overflow)
                }
            case S_IFDIR:
                if depth >= maxDepth {
                    counters.depthLimited += 1
                    continue
                }
                let childFD = openat(
                    fd, name,
                    O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
                )
                guard childFD >= 0 else {
                    counters.unreadableDirectories += 1
                    continue
                }
                guard let childStream = fdopendir(childFD) else {
                    close(childFD)
                    counters.unreadableDirectories += 1
                    continue
                }
                let stopped = walk(
                    directory: childStream,
                    depth: depth + 1,
                    isTopLevel: false,
                    remaining: &remaining,
                    itemCount: &itemCount,
                    latest: &latest,
                    total: &total,
                    counters: &counters,
                    deadline: deadline
                )
                closedir(childStream)
                if stopped { return true }
            default:
                counters.special += 1
            }
        }
    }

    private static func addSaturated(_ value: UInt64, to total: inout UInt64, overflow: inout Bool) {
        let (sum, didOverflow) = total.addingReportingOverflow(value)
        if didOverflow {
            total = .max
            overflow = true
        } else {
            total = sum
        }
    }

    private static func date(from time: timespec) -> Date {
        Date(
            timeIntervalSince1970:
                TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1_000_000_000
        )
    }

    private static func reason(_ code: Int32) -> String {
        switch code {
        case ENOENT: "路径不存在"
        case ENOTDIR: "不是目录"
        case EACCES, EPERM: "无读取权限"
        case ELOOP: "符号链接未跟随"
        default: String(cString: strerror(code))
        }
    }
}

/// F007 · 本地 Time Machine 快照只读盘点。
///
/// - 只解析 `tmutil listlocalsnapshots /` 的文本输出，不删除快照、不执行 `tmutil delete`；
/// - 不区分系统可清除空间、Time Machine 备份盘或第三方快照；
/// - 重复快照名去重后按解析出的日期降序排列（同日按名称升序），无法解析日期的
///   快照保留在末尾并按名称升序；
/// - 日期按快照名中的字面时间 `YYYY-MM-DD-HHMMSS` 解析，默认使用 UTC 格里高利历，
///   不推断本机时区；调用方可传入 `calendar` 固定时区。
public enum LocalSnapshotAudit {
    public struct Snapshot: Identifiable, Equatable, Sendable {
        /// 去重后的快照名，稳定唯一。
        public let id: String
        public let name: String
        /// 能解析则解析，否则 nil。
        public let date: Date?

        public init(id: String, name: String, date: Date?) {
            self.id = id
            self.name = name
            self.date = date
        }
    }

    public struct Report: Equatable, Sendable {
        public let snapshots: [Snapshot]
        /// 读取成功且输出版本可识别；错误文本、空输出或非预期 header 为 false。
        public let isAvailable: Bool
        /// 不可用原因或空结果说明。
        public let message: String?

        public init(snapshots: [Snapshot], isAvailable: Bool, message: String?) {
            self.snapshots = snapshots
            self.isAvailable = isAvailable
            self.message = message
        }
    }

    typealias CommandRunner = @Sendable (
        _ file: URL,
        _ arguments: [String],
        _ timeout: TimeInterval,
        _ cap: UInt64
    ) async throws -> BoundedReadCommand.Result

    private static let tmutilPath = "/usr/bin/tmutil"
    private static let commandCap: UInt64 = 64 * 1024
    private static let maxCommandTimeout: TimeInterval = 2.5

    /// 解析 `tmutil listlocalsnapshots /` 的文本输出。详见类型注释中的排序与时区约定。
    public static func parse(_ output: String, calendar: Calendar? = nil) -> Report {
        let cal = calendar ?? utcGregorian
        let lines = output
            .split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !lines.isEmpty else {
            return Report(
                snapshots: [],
                isAvailable: false,
                message: "本地快照列表输出为空，无法确认快照状态"
            )
        }

        var body = lines[...]
        if let first = body.first, isHeaderLike(first) {
            guard isExpectedHeader(first) else {
                return Report(
                    snapshots: [],
                    isAvailable: false,
                    message: "本地快照列表的磁盘标识不是 /，无法识别"
                )
            }
            body = body.dropFirst()
        }

        var seen = Set<String>()
        var snapshots: [Snapshot] = []
        for line in body {
            if isHeaderLike(line) {
                return Report(
                    snapshots: [],
                    isAvailable: false,
                    message: "本地快照列表出现非预期的磁盘标识行"
                )
            }
            if isNoSnapshotsNotice(line) { continue }
            guard !isErrorLike(line), isValidSnapshotName(line) else {
                return Report(
                    snapshots: [],
                    isAvailable: false,
                    message: "本地快照列表包含无法识别的文本"
                )
            }
            guard seen.insert(line).inserted else { continue }
            snapshots.append(Snapshot(
                id: line,
                name: line,
                date: parseDate(from: line, calendar: cal)
            ))
        }

        snapshots.sort { lhs, rhs in
            switch (lhs.date, rhs.date) {
            case let (left?, right?):
                if left != right { return left > right }
                return lhs.name < rhs.name
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return lhs.name < rhs.name
            }
        }

        let message: String? = snapshots.isEmpty ? "未发现本地 Time Machine 快照" : nil
        return Report(snapshots: snapshots, isAvailable: true, message: message)
    }

    /// 生产只读盘点：只执行 `tmutil listlocalsnapshots /`，固定 2.5 秒上限与 64 KB 输出上限。
    public static func local(deadlineSeconds: Double = 3) async -> Report {
        await local(deadlineSeconds: deadlineSeconds, runner: { file, arguments, timeout, cap in
            try await BoundedReadCommand.run(
                file,
                arguments: arguments,
                timeout: timeout,
                cap: cap
            )
        })
    }

    /// 测试注入入口：不启动真实 `tmutil`。`deadlineSeconds <= 0` 直接按超时处理。
    static func local(deadlineSeconds: Double = 3, runner: CommandRunner) async -> Report {
        let timeout = min(max(deadlineSeconds, 0), maxCommandTimeout)
        guard timeout > 0 else {
            return Report(snapshots: [], isAvailable: false, message: "检查本地快照超时")
        }
        do {
            try Task.checkCancellation()
            let result = try await runner(
                URL(fileURLWithPath: tmutilPath),
                ["listlocalsnapshots", "/"],
                timeout,
                commandCap
            )
            try Task.checkCancellation()
            if !result.stderr.isEmpty {
                return Report(
                    snapshots: [],
                    isAvailable: false,
                    message: "本地快照命令返回了诊断信息，无法确认快照状态"
                )
            }
            guard result.status == 0 else {
                return Report(
                    snapshots: [],
                    isAvailable: false,
                    message: "本地快照命令失败（退出码 \(result.status)）"
                )
            }
            guard let output = String(data: result.stdout, encoding: .utf8) else {
                return Report(
                    snapshots: [],
                    isAvailable: false,
                    message: "本地快照列表不是有效的 UTF-8 文本"
                )
            }
            return parse(output)
        } catch is CancellationError {
            return Report(snapshots: [], isAvailable: false, message: "已取消检查本地快照")
        } catch CLIError.timeout {
            return Report(snapshots: [], isAvailable: false, message: "检查本地快照超时")
        } catch CLIError.tooLarge {
            return Report(snapshots: [], isAvailable: false, message: "本地快照列表输出超过安全上限")
        } catch CLIError.failed(let code) {
            return Report(snapshots: [], isAvailable: false, message: "无法执行本地快照检查（\(code)）")
        } catch {
            return Report(snapshots: [], isAvailable: false, message: "无法执行本地快照检查")
        }
    }

    private static var utcGregorian: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        if let utc = TimeZone(secondsFromGMT: 0) {
            calendar.timeZone = utc
        }
        return calendar
    }

    private static func isHeaderLike(_ line: String) -> Bool {
        line == "Snapshots for disk" || line.hasPrefix("Snapshots for disk ")
    }

    private static func isExpectedHeader(_ line: String) -> Bool {
        line == "Snapshots for disk /:"
    }

    private static func isNoSnapshotsNotice(_ line: String) -> Bool {
        var normalized = line.lowercased()
        while normalized.hasSuffix(".") { normalized.removeLast() }
        return normalized == "no local snapshots" || normalized.hasPrefix("no local snapshots ")
    }

    private static func isErrorLike(_ line: String) -> Bool {
        let lower = line.lowercased()
        let prefixes = ["tmutil", "error", "fatal", "usage", "zsh", "bash", "sh:", "cannot", "failed"]
        if prefixes.contains(where: { lower.hasPrefix($0) }) { return true }
        let phrases = [
            "command not found", "operation not permitted", "no such file",
            "not permitted", "permission denied"
        ]
        return phrases.contains(where: { lower.contains($0) })
    }

    private static func isValidSnapshotName(_ line: String) -> Bool {
        guard !line.isEmpty else { return false }
        guard line.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return false }
        guard !line.contains("/"), !line.contains(":") else { return false }
        guard !line.hasPrefix("-") else { return false }
        return true
    }

    private static func parseDate(from name: String, calendar: Calendar) -> Date? {
        guard let match = name.firstMatch(of: #/[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}/#) else {
            return nil
        }
        let characters = Array(match.output)
        guard characters.count == 17 else { return nil }

        func number(_ range: Range<Int>) -> Int? {
            var value = 0
            for index in range {
                guard let ascii = characters[index].asciiValue, (48...57).contains(ascii) else {
                    return nil
                }
                value = value * 10 + Int(ascii - 48)
            }
            return value
        }

        guard let year = number(0..<4),
              let month = number(5..<7),
              let day = number(8..<10),
              let hour = number(11..<13),
              let minute = number(13..<15),
              let second = number(15..<17) else {
            return nil
        }

        var components = DateComponents()
        components.calendar = calendar
        components.timeZone = calendar.timeZone
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        guard let date = calendar.date(from: components) else { return nil }
        let check = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: date
        )
        guard check.year == year, check.month == month, check.day == day,
              check.hour == hour, check.minute == minute, check.second == second else {
            return nil
        }
        return date
    }
}
