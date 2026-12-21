import Darwin
import Foundation

/// F131 · Claude Code 重复对话只读扫描。
///
/// 只扫描固定目录 `.claude/projects` 下的 `.jsonl` 普通文件，按会话文件名分组：
/// 同一文件名出现在多个项目文件夹时保留最后修改时间最新的副本，其余较旧副本列为重复候选。
/// 只读取元数据，不读取对话正文；符号链接与特殊文件不跟随；最新副本缺失或修改时间
/// 缺失的分组不产生候选；受条目上限与时间预算约束。
public enum AIClaudeDuplicateAudit {
    public struct Duplicate: Identifiable, Equatable, Sendable {
        /// 重复副本相对 home 的路径，稳定唯一。
        public let id: String
        public let sessionID: String
        public let path: String
        public let keptPath: String
        public let lastModified: Date?
        public let logicalBytes: UInt64?
        public let keptLastModified: Date?

        public init(
            id: String,
            sessionID: String,
            path: String,
            keptPath: String,
            lastModified: Date?,
            logicalBytes: UInt64?,
            keptLastModified: Date?
        ) {
            self.id = id
            self.sessionID = sessionID
            self.path = path
            self.keptPath = keptPath
            self.lastModified = lastModified
            self.logicalBytes = logicalBytes
            self.keptLastModified = keptLastModified
        }
    }

    public struct Report: Equatable, Sendable {
        public let scannedCount: Int
        public let duplicates: [Duplicate]
        public let incomplete: [String]

        public init(scannedCount: Int, duplicates: [Duplicate], incomplete: [String]) {
            self.scannedCount = scannedCount
            self.duplicates = duplicates
            self.incomplete = incomplete
        }
    }

    public static let source = ".claude/projects"
    public static let note = "仅比较 .claude/projects 下的会话文件名与元数据：同一文件名保留最新副本，较旧副本列为重复候选；不读取对话正文，最新副本缺失或变化时阻止删除。"

    private struct Entry {
        let relativePath: String
        let name: String
        let lastModified: Date
        let bytes: UInt64
    }

    private static let maxDepth = 32
    private static let maxEntries = 5_000
    private static let maxNotes = 64

    public static func local(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Report {
        scan(home: home)
    }

    public static func scan(home: URL, deadlineSeconds: Double = 3) -> Report {
        guard home.isFileURL else {
            return Report(scannedCount: 0, duplicates: [], incomplete: ["主目录路径无效，未检查"])
        }
        let homePath = home.standardizedFileURL.path
        let homeFD = homePath.withCString { Darwin.open($0, O_RDONLY | O_DIRECTORY | O_CLOEXEC) }
        guard homeFD >= 0 else {
            return Report(scannedCount: 0, duplicates: [], incomplete: ["无法打开主目录，未检查"])
        }
        defer { close(homeFD) }
        var current = homeFD
        var owned: Int32 = -1
        defer { if owned >= 0 { close(owned) } }
        for component in [".claude", "projects"] {
            let next = openat(current, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0 {
                let code = errno
                if code == ENOENT { return Report(scannedCount: 0, duplicates: [], incomplete: []) }
                return Report(
                    scannedCount: 0,
                    duplicates: [],
                    incomplete: ["无法读取 \(source)：\(failureReason(code))"]
                )
            }
            if owned >= 0 { close(owned) }
            owned = next
            current = next
        }
        var entries: [Entry] = []
        var notes: [String] = []
        var state = WalkState(
            deadline: ProcessInfo.processInfo.systemUptime + max(0, deadlineSeconds),
            entriesRemaining: maxEntries
        )
        walk(
            fd: current,
            relativeDirectory: source,
            depth: 0,
            entries: &entries,
            notes: &notes,
            state: &state
        )
        let grouped = Dictionary(grouping: entries, by: \.name)
        var duplicates: [Duplicate] = []
        for (name, group) in grouped where group.count >= 2 {
            let sorted = group.sorted { lhs, rhs in
                if lhs.lastModified == rhs.lastModified { return lhs.relativePath < rhs.relativePath }
                return lhs.lastModified > rhs.lastModified
            }
            guard let kept = sorted.first else { continue }
            for candidate in sorted.dropFirst() {
                duplicates.append(
                    Duplicate(
                        id: candidate.relativePath,
                        sessionID: name,
                        path: candidate.relativePath,
                        keptPath: kept.relativePath,
                        lastModified: candidate.lastModified,
                        logicalBytes: candidate.bytes,
                        keptLastModified: kept.lastModified
                    )
                )
            }
        }
        duplicates.sort { $0.id < $1.id }
        return Report(scannedCount: entries.count, duplicates: duplicates, incomplete: notes)
    }

    private struct WalkState {
        let deadline: TimeInterval
        var entriesRemaining: Int
        var stopped = false
    }

    private static func note(_ text: String, into notes: inout [String]) {
        guard notes.count < maxNotes, !notes.contains(text) else { return }
        notes.append(text)
    }

    private static func walk(
        fd: Int32,
        relativeDirectory: String,
        depth: Int,
        entries: inout [Entry],
        notes: inout [String],
        state: inout WalkState
    ) {
        if state.stopped { return }
        if Task.isCancelled {
            note("检查已取消", into: &notes)
            state.stopped = true
            return
        }
        if depth >= maxDepth {
            note("达到目录深度上限，部分会话未检查", into: &notes)
            return
        }
        if ProcessInfo.processInfo.systemUptime >= state.deadline {
            note("超过时间预算，部分会话未检查", into: &notes)
            state.stopped = true
            return
        }
        let copy = dup(fd)
        guard copy >= 0, let dir = fdopendir(copy) else {
            if copy >= 0 { close(copy) }
            note("部分目录无法读取", into: &notes)
            return
        }
        defer { closedir(dir) }
        while true {
            if state.stopped { return }
            if Task.isCancelled {
                note("检查已取消", into: &notes)
                state.stopped = true
                return
            }
            if ProcessInfo.processInfo.systemUptime >= state.deadline {
                note("超过时间预算，部分会话未检查", into: &notes)
                state.stopped = true
                return
            }
            errno = 0
            guard let entry = readdir(dir) else {
                if errno != 0 { note("部分目录无法读取", into: &notes) }
                return
            }
            let name = entryName(entry)
            if name == "." || name == ".." { continue }
            guard state.entriesRemaining > 0 else {
                note("达到条目上限，部分会话未检查", into: &notes)
                state.stopped = true
                return
            }
            state.entriesRemaining -= 1
            var info = stat()
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                note("部分条目元数据无法读取", into: &notes)
                continue
            }
            switch info.st_mode & S_IFMT {
            case S_IFREG:
                guard name.hasSuffix(".jsonl") else { continue }
                guard let modified = date(from: info.st_mtimespec) else {
                    note("部分会话缺少修改时间，未参与重复判断", into: &notes)
                    continue
                }
                entries.append(
                    Entry(
                        relativePath: relativeDirectory + "/" + name,
                        name: name,
                        lastModified: modified,
                        bytes: UInt64(max(0, info.st_size))
                    )
                )
            case S_IFDIR:
                if depth + 1 >= maxDepth {
                    note("达到目录深度上限，部分会话未检查", into: &notes)
                    continue
                }
                let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if child < 0 {
                    let code = errno
                    if code == ELOOP {
                        note("跳过会话符号链接", into: &notes)
                    } else {
                        note("部分目录无法读取", into: &notes)
                    }
                    continue
                }
                walk(
                    fd: child,
                    relativeDirectory: relativeDirectory + "/" + name,
                    depth: depth + 1,
                    entries: &entries,
                    notes: &notes,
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
}
