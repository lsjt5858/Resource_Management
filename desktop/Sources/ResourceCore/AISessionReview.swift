import Darwin
import Foundation

/// F015 / F136 · 只读会话审查。
///
/// 固定扫描三个会话目录（相对传入的 `root`）：
/// - `.claude/projects` → 「Claude Code」
/// - `.codex/sessions` → 「Codex」
/// - `.codex/archived_sessions` → 「Codex」
///
/// 读取边界：
/// - 只统计 `.jsonl` 常规文件的元数据（逻辑大小 `st_size`、最后修改时间），
///   不读取对话正文；`missingProjects` 例外，只读取每个文件开头最多 64 KB
///   的 JSONL 行以查找 `cwd` 字段，不保留其他字段或正文；
/// - 目录逐项用 `openat` / `fstatat(AT_SYMLINK_NOFOLLOW)` 遍历，符号链接与
///   特殊文件一律跳过并记入 `incomplete`，不跟随到 `root` 以外；
/// - 递归深度上限 32、条目上限 5000、整体时间上限 4 秒（`ContinuousClock`）；
/// - 全程只读，不修改、不删除任何文件，也不执行外部命令；
/// - 取消通过 `Task.checkCancellation()` 检查：因公开方法不抛出，取消时返回
///   已收集结果为空、`incomplete` 含「扫描已取消」的报告，不伪装成完整空结果。
public enum AISessionReview {
    public struct SessionRecord: Identifiable, Equatable, Sendable {
        public let id: String
        public let tool: String
        public let source: String
        public let lastModified: Date?
        public let logicalBytes: UInt64?

        public init(
            id: String,
            tool: String,
            source: String,
            lastModified: Date?,
            logicalBytes: UInt64?
        ) {
            self.id = id
            self.tool = tool
            self.source = source
            self.lastModified = lastModified
            self.logicalBytes = logicalBytes
        }
    }

    public struct RetentionReport: Equatable, Sendable {
        public let retentionDays: Int
        public let scannedCount: Int
        public let scannedBytes: UInt64
        public let candidates: [SessionRecord]
        public let candidateBytes: UInt64
        public let incomplete: [String]

        public init(
            retentionDays: Int,
            scannedCount: Int,
            scannedBytes: UInt64,
            candidates: [SessionRecord],
            candidateBytes: UInt64,
            incomplete: [String]
        ) {
            self.retentionDays = retentionDays
            self.scannedCount = scannedCount
            self.scannedBytes = scannedBytes
            self.candidates = candidates
            self.candidateBytes = candidateBytes
            self.incomplete = incomplete
        }
    }

    public struct MissingProjectItem: Identifiable, Equatable, Sendable {
        public let id: String
        public let tool: String
        public let projectPath: String
        public let lastModified: Date?
        public let logicalBytes: UInt64?

        public init(
            id: String,
            tool: String,
            projectPath: String,
            lastModified: Date?,
            logicalBytes: UInt64?
        ) {
            self.id = id
            self.tool = tool
            self.projectPath = projectPath
            self.lastModified = lastModified
            self.logicalBytes = logicalBytes
        }
    }

    public struct MissingProjectReport: Equatable, Sendable {
        public let missing: [MissingProjectItem]
        public let checked: Int
        public let unknown: Int
        public let incomplete: [String]

        public init(
            missing: [MissingProjectItem],
            checked: Int,
            unknown: Int,
            incomplete: [String]
        ) {
            self.missing = missing
            self.checked = checked
            self.unknown = unknown
            self.incomplete = incomplete
        }
    }

    struct ScanLimits: Sendable {
        var maxEntries: Int = 5_000
        var maxDepth: Int = 32
        var timeLimit: Duration = .seconds(4)
    }

    private struct Rule: Sendable {
        let tool: String
        let source: String
        let components: [String]
    }

    private static let rules: [Rule] = [
        Rule(tool: "Claude Code", source: ".claude/projects", components: [".claude", "projects"]),
        Rule(tool: "Codex", source: ".codex/sessions", components: [".codex", "sessions"]),
        Rule(tool: "Codex", source: ".codex/archived_sessions", components: [".codex", "archived_sessions"])
    ]

    /// 读取会话文件前缀的硬上限。只用于提取 `cwd`，超出的内容不会被读取。
    private static let maxPrefixBytes = 64 * 1024

    /// F015 · 按保留期列出会话。
    ///
    /// 候选条件为 `now.timeIntervalSince(lastModified) >= max(0, days) * 86400`，
    /// 恰好等于保留期边界（N 天前）的会话计入候选；`lastModified` 缺失的会话计入
    /// `scannedCount`/`scannedBytes` 但不会成为候选。`days <= 0` 归一化为 0 天，
    /// 即不晚于 `now` 的会话都视为候选；`retentionDays` 也记录归一化后的天数。
    public static func retention(days: Int, now: Date = Date(), root: URL) -> RetentionReport {
        retention(days: days, now: now, root: root, limits: ScanLimits())
    }

    static func retention(days: Int, now: Date, root: URL, limits: ScanLimits) -> RetentionReport {
        let effectiveDays = max(0, days)
        do {
            let outcome = try scan(root: root, limits: limits, readCWD: false)
            return retentionReport(
                days: effectiveDays,
                now: now,
                records: outcome.sessions.map(\.record),
                incomplete: outcome.incomplete
            )
        } catch is CancellationError {
            return cancelledRetention(days: effectiveDays)
        } catch {
            return RetentionReport(
                retentionDays: effectiveDays,
                scannedCount: 0,
                scannedBytes: 0,
                candidates: [],
                candidateBytes: 0,
                incomplete: ["扫描失败"]
            )
        }
    }

    /// F015 · 使用当前用户主目录作为 `root`。
    public static func localRetention(days: Int, now: Date = Date()) -> RetentionReport {
        retention(days: days, now: now, root: FileManager.default.homeDirectoryForCurrentUser)
    }

    /// F136 · 列出找不到项目文件夹的会话。
    ///
    /// 对每个会话文件只读取开头最多 64 KB，逐行查找第一个字符串字段 `cwd`
    /// （Claude Code 顶层 `cwd` 或 Codex `payload.cwd`）。只保留 `cwd` 路径、
    /// 工具名、最后修改时间与逻辑大小；对话正文与其他字段不会进入报告。
    /// `cwd` 不是以 `/` 开头的绝对路径、无法解析或 `stat` 遇到非缺失错误时计入
    /// `unknown`；`stat` 返回 `ENOENT`/`ENOTDIR` 时计入 `missing`（同时计入
    /// `checked`）；`stat` 成功时只计入 `checked`。
    public static func missingProjects(root: URL) -> MissingProjectReport {
        missingProjects(root: root, limits: ScanLimits())
    }

    static func missingProjects(root: URL, limits: ScanLimits) -> MissingProjectReport {
        do {
            let outcome = try scan(root: root, limits: limits, readCWD: true)
            return missingReport(sessions: outcome.sessions, incomplete: outcome.incomplete)
        } catch is CancellationError {
            return MissingProjectReport(missing: [], checked: 0, unknown: 0, incomplete: ["扫描已取消"])
        } catch {
            return MissingProjectReport(missing: [], checked: 0, unknown: 0, incomplete: ["扫描失败"])
        }
    }

    /// F136 · 使用当前用户主目录作为 `root`。
    public static func localMissingProjects() -> MissingProjectReport {
        missingProjects(root: FileManager.default.homeDirectoryForCurrentUser)
    }

    // MARK: - Report assembly

    static func retentionReport(
        days: Int,
        now: Date,
        records: [SessionRecord],
        incomplete: [String]
    ) -> RetentionReport {
        let effectiveDays = max(0, days)
        let sorted = sortedRecords(records)
        let threshold = Double(effectiveDays) * 86_400
        var scannedBytes: UInt64 = 0
        var candidateBytes: UInt64 = 0
        var candidates: [SessionRecord] = []

        for record in sorted {
            if let bytes = record.logicalBytes {
                scannedBytes = saturatingAdd(scannedBytes, bytes)
            }
            guard let modified = record.lastModified else { continue }
            guard now.timeIntervalSince(modified) >= threshold else { continue }
            candidates.append(record)
            if let bytes = record.logicalBytes {
                candidateBytes = saturatingAdd(candidateBytes, bytes)
            }
        }

        return RetentionReport(
            retentionDays: effectiveDays,
            scannedCount: sorted.count,
            scannedBytes: scannedBytes,
            candidates: candidates,
            candidateBytes: candidateBytes,
            incomplete: incomplete
        )
    }

    private static func missingReport(
        sessions: [ScannedSession],
        incomplete: [String]
    ) -> MissingProjectReport {
        var checked = 0
        var unknown = 0
        var missing: [MissingProjectItem] = []

        for session in sessions {
            guard session.cwdReadable, let cwd = session.cwd else {
                unknown += 1
                continue
            }
            switch projectState(for: cwd) {
            case .exists:
                checked += 1
            case .missing:
                checked += 1
                missing.append(
                    MissingProjectItem(
                        id: session.record.id,
                        tool: session.record.tool,
                        projectPath: cwd,
                        lastModified: session.record.lastModified,
                        logicalBytes: session.record.logicalBytes
                    )
                )
            case .invalid, .unknown:
                unknown += 1
            }
        }

        missing.sort { lhs, rhs in
            if lhs.tool != rhs.tool { return lhs.tool < rhs.tool }
            if lhs.projectPath != rhs.projectPath { return lhs.projectPath < rhs.projectPath }
            return lhs.id < rhs.id
        }

        return MissingProjectReport(
            missing: missing,
            checked: checked,
            unknown: unknown,
            incomplete: incomplete
        )
    }

    private static func cancelledRetention(days: Int) -> RetentionReport {
        RetentionReport(
            retentionDays: days,
            scannedCount: 0,
            scannedBytes: 0,
            candidates: [],
            candidateBytes: 0,
            incomplete: ["扫描已取消"]
        )
    }

    private static func sortedRecords(_ records: [SessionRecord]) -> [SessionRecord] {
        records.sorted { lhs, rhs in
            if lhs.tool != rhs.tool { return lhs.tool < rhs.tool }
            return lhs.id < rhs.id
        }
    }

    private static func saturatingAdd(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? .max : sum
    }

    // MARK: - Scanning

    private struct ScannedSession {
        let record: SessionRecord
        let cwd: String?
        let cwdReadable: Bool
    }

    private struct ScanOutcome {
        let sessions: [ScannedSession]
        let incomplete: [String]
    }

    private struct ScanState {
        let limits: ScanLimits
        let deadline: ContinuousClock.Instant
        let readCWD: Bool
        var budget: Int
        var sessions: [ScannedSession] = []
        var incomplete: [String] = []
        var stopped = false

        init(limits: ScanLimits, readCWD: Bool) {
            self.limits = limits
            self.deadline = ContinuousClock.now.advanced(by: limits.timeLimit)
            self.readCWD = readCWD
            self.budget = max(0, limits.maxEntries)
        }

        mutating func note(_ text: String) {
            guard incomplete.count < 64, !incomplete.contains(text) else { return }
            incomplete.append(text)
        }

        mutating func reachTimeLimit() {
            stopped = true
            note("达到时间上限，部分会话未检查")
        }

        mutating func reachEntryLimit() {
            stopped = true
            note("达到条目上限，部分会话未检查")
        }
    }

    private static func scan(root: URL, limits: ScanLimits, readCWD: Bool) throws -> ScanOutcome {
        var state = ScanState(limits: limits, readCWD: readCWD)
        guard root.isFileURL else {
            state.note("无法打开所选目录：路径无效")
            return ScanOutcome(sessions: [], incomplete: state.incomplete)
        }
        try Task.checkCancellation()
        let rootFD = root.path.withCString { Darwin.open($0, O_RDONLY | O_DIRECTORY | O_CLOEXEC) }
        guard rootFD >= 0 else {
            let code = errno
            state.note("无法打开所选目录：\(failureReason(code))")
            return ScanOutcome(sessions: [], incomplete: state.incomplete)
        }
        defer { close(rootFD) }
        var rootInfo = stat()
        guard fstat(rootFD, &rootInfo) == 0 else {
            state.note("无法读取所选目录元数据")
            return ScanOutcome(sessions: [], incomplete: state.incomplete)
        }

        for rule in rules {
            try Task.checkCancellation()
            if state.stopped { break }
            if ContinuousClock.now >= state.deadline {
                state.reachTimeLimit()
                break
            }
            guard let ruleFD = openRule(rule, rootFD: rootFD, rootDevice: rootInfo.st_dev, state: &state) else {
                continue
            }
            defer { close(ruleFD) }
            if state.budget <= 0 {
                state.reachEntryLimit()
                break
            }
            try walk(
                fd: ruleFD,
                device: rootInfo.st_dev,
                rule: rule,
                relativeDirectory: rule.source,
                depth: 0,
                state: &state
            )
        }
        return ScanOutcome(sessions: state.sessions, incomplete: state.incomplete)
    }

    private static func openRule(
        _ rule: Rule,
        rootFD: Int32,
        rootDevice: dev_t,
        state: inout ScanState
    ) -> Int32? {
        var owned: Int32 = -1
        var current = rootFD
        for component in rule.components {
            let next = openat(current, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0 {
                let code = errno
                if owned >= 0 { close(owned) }
                // 固定会话根不存在属于正常情况（未安装该工具），不记为读取失败。
                if code == ENOENT { return nil }
                state.note("无法读取 \(rule.source)：\(failureReason(code))")
                return nil
            }
            if owned >= 0 { close(owned) }
            owned = next
            current = next
        }
        guard owned >= 0 else { return nil }
        var info = stat()
        guard fstat(owned, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            close(owned)
            state.note("无法读取 \(rule.source)：目录元数据不可用")
            return nil
        }
        guard info.st_dev == rootDevice else {
            close(owned)
            state.note("跳过跨卷目录：\(rule.source)")
            return nil
        }
        return owned
    }

    private static func walk(
        fd: Int32,
        device: dev_t,
        rule: Rule,
        relativeDirectory: String,
        depth: Int,
        state: inout ScanState
    ) throws {
        try Task.checkCancellation()
        if state.stopped { return }
        if depth >= state.limits.maxDepth {
            state.note("达到目录深度上限，部分会话未检查")
            return
        }
        if ContinuousClock.now >= state.deadline {
            state.reachTimeLimit()
            return
        }
        let copy = dup(fd)
        guard copy >= 0 else {
            state.note("部分目录无法读取")
            return
        }
        guard let dir = fdopendir(copy) else {
            close(copy)
            state.note("部分目录无法读取")
            return
        }
        defer { closedir(dir) }

        while true {
            try Task.checkCancellation()
            if state.stopped { return }
            if ContinuousClock.now >= state.deadline {
                state.reachTimeLimit()
                return
            }
            errno = 0
            guard let entry = readdir(dir) else {
                if errno != 0 { state.note("部分目录无法读取") }
                return
            }
            let name = entryName(entry)
            if name == "." || name == ".." { continue }
            guard state.budget > 0 else {
                state.reachEntryLimit()
                return
            }
            state.budget -= 1

            var info = stat()
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                state.note("部分条目元数据无法读取")
                continue
            }
            switch info.st_mode & S_IFMT {
            case S_IFREG:
                guard name.hasSuffix(".jsonl") else { continue }
                let relative = relativeDirectory + "/" + name
                let record = SessionRecord(
                    id: relative,
                    tool: rule.tool,
                    source: rule.source,
                    lastModified: date(from: info.st_mtimespec),
                    logicalBytes: UInt64(max(0, info.st_size))
                )
                var cwd: String?
                var cwdReadable = true
                if state.readCWD {
                    switch try readPrefixCWD(dirFD: fd, name: name, state: &state) {
                    case .found(let value):
                        cwd = value
                    case .unreadable:
                        cwdReadable = false
                    }
                }
                state.sessions.append(
                    ScannedSession(record: record, cwd: cwd, cwdReadable: cwdReadable)
                )
            case S_IFDIR:
                if depth + 1 >= state.limits.maxDepth {
                    state.note("达到目录深度上限，部分会话未检查")
                    continue
                }
                let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else {
                    let code = errno
                    state.note(code == ELOOP ? "跳过符号链接或特殊文件" : "部分目录无法读取")
                    continue
                }
                do {
                    defer { close(child) }
                    var opened = stat()
                    guard fstat(child, &opened) == 0,
                          opened.st_dev == device,
                          opened.st_dev == info.st_dev,
                          opened.st_ino == info.st_ino else {
                        state.note("跳过跨卷或已变更的目录")
                        continue
                    }
                    try walk(
                        fd: child,
                        device: device,
                        rule: rule,
                        relativeDirectory: relativeDirectory + "/" + name,
                        depth: depth + 1,
                        state: &state
                    )
                }
            default:
                // 符号链接、FIFO、套接字、设备等：不打开、不跟随。
                state.note("跳过符号链接或特殊文件")
            }
        }
    }

    private static func entryName(_ entry: UnsafeMutablePointer<dirent>) -> String {
        withUnsafePointer(to: &entry.pointee.d_name) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { name in
                String(cString: name)
            }
        }
    }

    // MARK: - Bounded cwd extraction

    private enum PrefixOutcome {
        case found(String?)
        case unreadable
    }

    /// 打开会话文件并最多读取前 64 KB；`O_NOFOLLOW` 拒绝符号链接，`fstat` 确认
    /// 常规文件，防止路径被替换成链接、目录、FIFO 或超大文件。
    private static func readPrefixCWD(
        dirFD: Int32,
        name: String,
        state: inout ScanState
    ) throws -> PrefixOutcome {
        try Task.checkCancellation()
        let fd = openat(dirFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            let code = errno
            if code == ELOOP {
                state.note("跳过符号链接或特殊文件")
            } else {
                state.note("部分会话前置元数据无法读取")
            }
            return .unreadable
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            state.note("跳过符号链接或特殊文件")
            return .unreadable
        }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while data.count < maxPrefixBytes {
            try Task.checkCancellation()
            if ContinuousClock.now >= state.deadline {
                state.reachTimeLimit()
                return .unreadable
            }
            let want = min(maxPrefixBytes - data.count, buffer.count)
            let readCount = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(fd, base, want)
            }
            if readCount < 0 {
                if errno == EINTR { continue }
                state.note("部分会话前置元数据无法读取")
                return .unreadable
            }
            if readCount == 0 { break }
            data.append(contentsOf: buffer[0..<readCount])
        }
        return .found(extractCWD(from: data))
    }

    /// 逐行解析 JSONL，只返回第一个字符串 `cwd`（顶层或 `payload.cwd`）。
    /// 其他字段与对话正文只在这个局部作用域内存在，不返回、不记录。
    private static func extractCWD(from data: Data) -> String? {
        var lineStart = data.startIndex
        while lineStart < data.endIndex {
            let lineEnd = data[lineStart...].firstIndex(of: 0x0A) ?? data.endIndex
            var slice = data[lineStart..<lineEnd]
            while let first = slice.first, first == 0x20 || first == 0x09 || first == 0x0D || first == 0x0A {
                slice = slice.dropFirst()
            }
            while let last = slice.last, last == 0x20 || last == 0x09 || last == 0x0D || last == 0x0A {
                slice = slice.dropLast()
            }
            if !slice.isEmpty,
               let raw = try? JSONSerialization.jsonObject(with: Data(slice)),
               let object = raw as? [String: Any] {
                if let cwd = object["cwd"] as? String {
                    return cwd
                }
                if let payload = object["payload"] as? [String: Any],
                   let cwd = payload["cwd"] as? String {
                    return cwd
                }
            }
            if lineEnd == data.endIndex { break }
            lineStart = data.index(after: lineEnd)
        }
        return nil
    }

    // MARK: - Project path existence

    private enum ProjectState {
        case exists
        case missing
        case invalid
        case unknown
    }

    /// 只对提取到的 cwd 做存在性 stat，不打开、不遍历目录。
    private static func projectState(for path: String) -> ProjectState {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return .invalid }
        var info = stat()
        let result = path.withCString { stat($0, &info) }
        if result == 0 { return .exists }
        switch errno {
        case ENOENT, ENOTDIR:
            return .missing
        default:
            return .unknown
        }
    }

    // MARK: - Helpers

    private static func date(from time: timespec) -> Date {
        Date(timeIntervalSince1970: TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1_000_000_000)
    }

    private static func failureReason(_ code: Int32) -> String {
        switch code {
        case ENOENT: "目录不存在"
        case ENOTDIR: "路径不是目录"
        case EACCES, EPERM: "权限不足"
        case ELOOP: "路径为符号链接"
        default: String(cString: strerror(code))
        }
    }
}
