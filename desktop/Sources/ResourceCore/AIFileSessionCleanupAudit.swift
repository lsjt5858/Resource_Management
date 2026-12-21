import Darwin
import Foundation

/// F124 / F126 / F159 · 文件型 AI 会话历史只读扫描。
///
/// 固定扫描四类文件型会话目录（相对 `root`）：
/// - Claude Code：`.claude/projects`
/// - Codex：`.codex/sessions`、`.codex/archived_sessions`
/// - Pi：`.pi/agent/sessions`
///
/// 只读取 `.jsonl` 普通文件的元数据（最后修改时间与逻辑大小），不读取对话正文；
/// 符号链接与特殊文件不跟随；受条目上限与时间预算约束。Cursor 等数据库型历史不在此范围。
public enum AIFileSessionCleanupAudit {
    public struct Session: Identifiable, Equatable, Sendable {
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

    public struct Report: Equatable, Sendable {
        public let retentionDays: Int
        public let scannedCount: Int
        public let scannedBytes: UInt64
        public let candidates: [Session]
        public let candidateBytes: UInt64
        public let incomplete: [String]

        public init(
            retentionDays: Int,
            scannedCount: Int,
            scannedBytes: UInt64,
            candidates: [Session],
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

    public static let tools = ["Claude Code", "Codex", "Pi"]
    public static let note = "仅处理文件型会话历史（Claude Code、Codex、Pi）；Cursor 等数据库型历史需单独处理。只读取会话元数据，不读取对话正文。"

    private static let piSource = ".pi/agent/sessions"
    private static let maxDepth = 32
    private static let maxNotes = 64

    public static func localRetention(days: Int, now: Date = Date()) -> Report {
        retention(days: days, now: now, root: FileManager.default.homeDirectoryForCurrentUser)
    }

    public static func retention(days: Int, now: Date = Date(), root: URL) -> Report {
        let effectiveDays = max(0, days)
        let base = AISessionReview.retention(days: effectiveDays, now: now, root: root)
        var sessions = base.candidates.map {
            Session(
                id: $0.id,
                tool: $0.tool,
                source: $0.source,
                lastModified: $0.lastModified,
                logicalBytes: $0.logicalBytes
            )
        }
        let pi = scanPi(root: root, days: effectiveDays, now: now)
        sessions += pi.candidates
        sessions.sort { lhs, rhs in
            let left = lhs.lastModified ?? .distantPast
            let right = rhs.lastModified ?? .distantPast
            if left == right { return lhs.id < rhs.id }
            return left > right
        }
        let candidateBytes = sessions.reduce(UInt64(0)) { saturatingAdd($0, $1.logicalBytes ?? 0) }
        return Report(
            retentionDays: effectiveDays,
            scannedCount: base.scannedCount + pi.scannedCount,
            scannedBytes: saturatingAdd(base.scannedBytes, pi.scannedBytes),
            candidates: sessions,
            candidateBytes: candidateBytes,
            incomplete: base.incomplete + pi.incomplete
        )
    }

    private struct PiScan {
        var scannedCount = 0
        var scannedBytes: UInt64 = 0
        var candidates: [Session] = []
        var incomplete: [String] = []
        var stopped = false
        var entriesRemaining = 5_000
        var deadline = ProcessInfo.processInfo.systemUptime + 3

        mutating func note(_ text: String) {
            guard incomplete.count < maxNotes, !incomplete.contains(text) else { return }
            incomplete.append(text)
        }
    }

    private static func scanPi(root: URL, days: Int, now: Date) -> PiScan {
        var state = PiScan()
        guard root.isFileURL else {
            state.note("根目录路径无效，未检查 Pi 会话")
            return state
        }
        let rootPath = root.standardizedFileURL.path
        let rootFD = rootPath.withCString { Darwin.open($0, O_RDONLY | O_DIRECTORY | O_CLOEXEC) }
        guard rootFD >= 0 else {
            state.note("无法打开主目录，未检查 Pi 会话")
            return state
        }
        defer { close(rootFD) }
        var current = rootFD
        var owned: Int32 = -1
        defer { if owned >= 0 { close(owned) } }
        for component in [".pi", "agent", "sessions"] {
            let next = openat(current, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0 {
                let code = errno
                if code == ENOENT { return state }
                state.note("无法读取 \(piSource)：\(failureReason(code))")
                return state
            }
            if owned >= 0 { close(owned) }
            owned = next
            current = next
        }
        let threshold = Double(days) * 86_400
        walkPi(
            fd: current,
            relativeDirectory: piSource,
            depth: 0,
            threshold: threshold,
            now: now,
            state: &state
        )
        return state
    }

    private static func walkPi(
        fd: Int32,
        relativeDirectory: String,
        depth: Int,
        threshold: TimeInterval,
        now: Date,
        state: inout PiScan
    ) {
        if state.stopped { return }
        if Task.isCancelled {
            state.note("检查已取消")
            state.stopped = true
            return
        }
        if depth >= maxDepth {
            state.note("达到目录深度上限，部分 Pi 会话未检查")
            return
        }
        if ProcessInfo.processInfo.systemUptime >= state.deadline {
            state.note("超过时间预算，部分 Pi 会话未检查")
            state.stopped = true
            return
        }
        let copy = dup(fd)
        guard copy >= 0, let dir = fdopendir(copy) else {
            if copy >= 0 { close(copy) }
            state.note("部分 Pi 会话目录无法读取")
            return
        }
        defer { closedir(dir) }
        while true {
            if state.stopped { return }
            if Task.isCancelled {
                state.note("检查已取消")
                state.stopped = true
                return
            }
            if ProcessInfo.processInfo.systemUptime >= state.deadline {
                state.note("超过时间预算，部分 Pi 会话未检查")
                state.stopped = true
                return
            }
            errno = 0
            guard let entry = readdir(dir) else {
                if errno != 0 { state.note("部分 Pi 会话目录无法读取") }
                return
            }
            let name = entryName(entry)
            if name == "." || name == ".." { continue }
            guard state.entriesRemaining > 0 else {
                state.note("达到条目上限，部分 Pi 会话未检查")
                state.stopped = true
                return
            }
            state.entriesRemaining -= 1
            var info = stat()
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                state.note("部分 Pi 会话条目元数据无法读取")
                continue
            }
            switch info.st_mode & S_IFMT {
            case S_IFREG:
                guard name.hasSuffix(".jsonl") else { continue }
                let bytes = UInt64(max(0, info.st_size))
                state.scannedCount += 1
                state.scannedBytes = saturatingAdd(state.scannedBytes, bytes)
                let modified = date(from: info.st_mtimespec)
                guard let modified, now.timeIntervalSince(modified) >= threshold else { continue }
                state.candidates.append(
                    Session(
                        id: relativeDirectory + "/" + name,
                        tool: "Pi",
                        source: piSource,
                        lastModified: modified,
                        logicalBytes: bytes
                    )
                )
            case S_IFDIR:
                if depth + 1 >= maxDepth {
                    state.note("达到目录深度上限，部分 Pi 会话未检查")
                    continue
                }
                let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if child < 0 {
                    let code = errno
                    if code == ELOOP {
                        state.note("跳过 Pi 会话符号链接")
                    } else {
                        state.note("部分 Pi 会话目录无法读取")
                    }
                    continue
                }
                walkPi(
                    fd: child,
                    relativeDirectory: relativeDirectory + "/" + name,
                    depth: depth + 1,
                    threshold: threshold,
                    now: now,
                    state: &state
                )
                close(child)
            default:
                continue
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

    private static func date(from time: timespec) -> Date? {
        guard time.tv_sec != 0 || time.tv_nsec != 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1_000_000_000)
    }

    private static func failureReason(_ code: Int32) -> String {
        switch code {
        case ENOENT: return "目录不存在"
        case ENOTDIR: return "路径不是目录"
        case EACCES, EPERM: return "权限不足"
        case ELOOP: return "路径为符号链接"
        default: return String(cString: strerror(code))
        }
    }

    private static func saturatingAdd(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? .max : sum
    }
}
