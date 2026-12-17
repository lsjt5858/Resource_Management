import Darwin
import Foundation

/// F142 · 失效后台服务只读检测。
///
/// 只静态读取 launchd plist 中引用的程序路径，并对绝对路径执行一次 `stat`：
/// - 不调用 `launchctl`，不启动、停止、重载或删除任何服务；
/// - 不执行 plist 引用的程序，不读取程序内容，也不检查可执行权限位；
/// - 只提取 `Label` 与候选程序路径；`EnvironmentVariables`、额外参数、
///   `WorkingDirectory` 等不进入结果模型、界面或日志；
/// - 每个 plist 以 `O_RDONLY | O_NOFOLLOW | O_CLOEXEC` 打开，符号链接不跟随；
/// - 受文件数上限、单文件大小上限与整体时间预算约束。
public enum LaunchdProgramAudit {
    public struct Root: Sendable, Equatable, Identifiable {
        public let domain: StartupDomain
        public let url: URL

        public var id: String { domain.rawValue + "|" + url.path }

        public init(domain: StartupDomain, url: URL) {
            self.domain = domain
            self.url = url
        }
    }

    public struct Finding: Identifiable, Equatable, Sendable {
        /// plist 绝对路径，稳定唯一。
        public let id: String
        public let domain: StartupDomain
        /// plist 的 `Label`；缺失或非字符串时为 nil。
        public let label: String?
        public let fileName: String
        /// plist 中引用的绝对程序路径。
        public let programPath: String

        public init(
            id: String,
            domain: StartupDomain,
            label: String?,
            fileName: String,
            programPath: String
        ) {
            self.id = id
            self.domain = domain
            self.label = label
            self.fileName = fileName
            self.programPath = programPath
        }
    }

    public struct Report: Equatable, Sendable {
        public let findings: [Finding]
        /// 成功解析并完成程序路径检查的配置数（含存在与缺失）。
        public let checked: Int
        /// 相对路径、裸命令、非绝对路径、空路径或 `stat` 遇 EACCES/ELOOP 等无法核验的项数。
        public let skippedUnverifiable: Int
        /// 非法 plist、非字典根对象或空文件数。
        public let malformed: Int
        /// 打开失败（权限等）、读取失败、超单文件上限或非常规文件数。
        public let unreadable: Int
        /// 目录/条目超限、不可读目录、符号链接跳过等说明。
        public let incomplete: [String]
        /// 实际打开并检查过的来源 root 路径。
        public let checkedSources: [String]

        public init(
            findings: [Finding],
            checked: Int,
            skippedUnverifiable: Int,
            malformed: Int,
            unreadable: Int,
            incomplete: [String],
            checkedSources: [String]
        ) {
            self.findings = findings
            self.checked = checked
            self.skippedUnverifiable = skippedUnverifiable
            self.malformed = malformed
            self.unreadable = unreadable
            self.incomplete = incomplete
            self.checkedSources = checkedSources
        }
    }

    private static let maxPlistBytes = 512 * 1024
    private static let readChunk = 64 * 1024

    /// 生产只读检查：三个固定来源目录，不写入任何文件。
    public static func local() -> Report {
        audit(roots: [
            Root(domain: .userAgent, url: StartupDomain.userAgent.defaultRoot),
            Root(domain: .localAgent, url: StartupDomain.localAgent.defaultRoot),
            Root(domain: .localDaemon, url: StartupDomain.localDaemon.defaultRoot)
        ])
    }

    /// 只检查每个来源根目录下的直接 `.plist` 普通文件，不递归、不跟随符号链接。
    /// 根目录不存在时静默跳过；上限或预算耗尽时在 `incomplete` 说明并停止。
    public static func audit(
        roots: [Root],
        limit: Int = 2000,
        deadlineSeconds: Double = 4
    ) -> Report {
        let deadline = ProcessInfo.processInfo.systemUptime + max(deadlineSeconds, 0)
        let fileLimit = max(limit, 0)
        var findings: [Finding] = []
        var checked = 0
        var skippedUnverifiable = 0
        var malformed = 0
        var unreadable = 0
        var incomplete: [String] = []
        var checkedSources: [String] = []
        var remaining = fileLimit
        var stopped = false

        for root in roots {
            if stopped { break }
            if ProcessInfo.processInfo.systemUptime >= deadline {
                incomplete.append("超过时间预算（\(deadlineSeconds) 秒），已停止检查：\(root.url.path)")
                stopped = true
                break
            }

            let rootURL = root.url.standardizedFileURL
            let rootPath = rootURL.path
            let dirfd = open(
                rootPath,
                O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
            )
            if dirfd < 0 {
                let code = errno
                switch code {
                case ENOENT, ENOTDIR:
                    // 目录不存在：静默跳过，不算不完整。
                    continue
                case ELOOP:
                    incomplete.append("跳过符号链接目录：\(rootPath)")
                default:
                    incomplete.append("无法读取目录（\(String(cString: strerror(code)))）：\(rootPath)")
                }
                continue
            }
            guard let stream = fdopendir(dirfd) else {
                let code = errno
                close(dirfd)
                incomplete.append("无法读取目录（\(String(cString: strerror(code)))）：\(rootPath)")
                continue
            }
            checkedSources.append(rootPath)

            do {
                defer { closedir(stream) }
                let streamFD = Darwin.dirfd(stream)
                while true {
                    if ProcessInfo.processInfo.systemUptime >= deadline {
                        incomplete.append("超过时间预算（\(deadlineSeconds) 秒），已停止检查：\(rootPath)")
                        stopped = true
                        break
                    }
                    errno = 0
                    guard let entry = readdir(stream) else {
                        if errno != 0 {
                            incomplete.append("读取目录失败（\(String(cString: strerror(errno)))）：\(rootPath)")
                        }
                        break
                    }
                    let name = withUnsafePointer(to: &entry.pointee.d_name) {
                        $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<dirent>.size) {
                            String(cString: $0)
                        }
                    }
                    if name == "." || name == ".." { continue }
                    guard name.hasSuffix(".plist") else { continue }

                    if remaining <= 0 {
                        incomplete.append("达到文件检查上限（\(fileLimit)），已停止检查：\(rootPath)")
                        stopped = true
                        break
                    }
                    remaining -= 1

                    let itemPath = childPath(rootPath, name)
                    let fd = openat(streamFD, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
                    if fd < 0 {
                        let code = errno
                        switch code {
                        case ELOOP:
                            // 符号链接被 O_NOFOLLOW 拒绝，不跟随也不读取目标。
                            incomplete.append("跳过符号链接：\(itemPath)")
                        case ENOENT:
                            incomplete.append("条目已消失：\(itemPath)")
                        default:
                            unreadable += 1
                        }
                        continue
                    }

                    var status = stat()
                    guard fstat(fd, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG else {
                        close(fd)
                        incomplete.append("跳过非常规文件：\(itemPath)")
                        continue
                    }
                    if status.st_size > Int64(maxPlistBytes) {
                        close(fd)
                        unreadable += 1
                        continue
                    }

                    let readOutcome = readBounded(fd: fd, cap: maxPlistBytes)
                    close(fd)
                    let data: Data
                    switch readOutcome {
                    case .success(let value):
                        data = value
                    case .tooLarge, .readError:
                        unreadable += 1
                        continue
                    }

                    guard let parsed = parsePlist(data) else {
                        malformed += 1
                        continue
                    }
                    guard let program = parsed.program, program.hasPrefix("/") else {
                        // 相对路径、裸命令、波浪线路径、空路径：无法据静态路径核验。
                        skippedUnverifiable += 1
                        continue
                    }

                    // 只做一次 stat（跟随程序自身的符号链接是允许的）；不检查可执行权限位，
                    // 以免把权限位差异误报成缺失；不读取或执行程序内容。
                    var programStatus = stat()
                    if stat(program, &programStatus) == 0 {
                        checked += 1
                        continue
                    }
                    let code = errno
                    if code == ENOENT || code == ENOTDIR {
                        checked += 1
                        findings.append(Finding(
                            id: itemPath,
                            domain: root.domain,
                            label: parsed.label,
                            fileName: name,
                            programPath: program
                        ))
                    } else {
                        // EACCES、ELOOP 等无法核验：绝不误报为缺失。
                        skippedUnverifiable += 1
                    }
                }
            }
            if stopped { break }
        }

        findings.sort { lhs, rhs in
            if lhs.domain.rawValue != rhs.domain.rawValue {
                return lhs.domain.rawValue < rhs.domain.rawValue
            }
            if lhs.fileName != rhs.fileName { return lhs.fileName < rhs.fileName }
            if lhs.programPath != rhs.programPath { return lhs.programPath < rhs.programPath }
            return lhs.id < rhs.id
        }

        return Report(
            findings: findings,
            checked: checked,
            skippedUnverifiable: skippedUnverifiable,
            malformed: malformed,
            unreadable: unreadable,
            incomplete: incomplete,
            checkedSources: checkedSources
        )
    }

    private struct ParsedPlist {
        let label: String?
        let program: String?
    }

    /// 只提取 `Label` 与一个候选程序路径；其余键立即丢弃。
    private static func parsePlist(_ data: Data) -> ParsedPlist? {
        guard !data.isEmpty else { return nil }
        guard let object = try? PropertyListSerialization.propertyList(
            from: data, options: [], format: nil
        ) else { return nil }
        guard let dict = object as? [String: Any] else { return nil }

        let label = (dict["Label"] as? String)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }

        let program: String?
        if let candidate = dict["Program"] as? String,
           !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // 非空 Program 优先于 ProgramArguments。
            program = candidate
        } else if let arguments = dict["ProgramArguments"] as? [Any],
                  let first = arguments.first(where: { $0 is String }) as? String {
            program = first
        } else {
            program = nil
        }
        return ParsedPlist(label: label, program: program)
    }

    private enum ReadOutcome {
        case success(Data)
        case tooLarge
        case readError
    }

    private static func readBounded(fd: Int32, cap: Int) -> ReadOutcome {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: readChunk)
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n < 0 {
                if errno == EINTR { continue }
                return .readError
            }
            if n == 0 { return .success(data) }
            if data.count + n > cap { return .tooLarge }
            data.append(buffer, count: n)
        }
    }

    private static func childPath(_ parent: String, _ name: String) -> String {
        parent.hasSuffix("/") ? parent + name : parent + "/" + name
    }
}

/// F144 · 30 天前窗口状态只读盘点。
///
/// 只检查 `Saved Application State` 根目录下的直接子目录，列出最后修改时间
/// 严格超过 N 天（默认 30 天）的候选，并递归合计候选目录内普通文件的逻辑大小：
/// - 不删除、不清理、不修改任何子项的时间、权限或内容；
/// - 全程使用 `lstat`/`fstatat(AT_SYMLINK_NOFOLLOW)` 与 `O_NOFOLLOW`，不跟随符号链接；
/// - 只对候选目录统计逻辑大小；遇符号链接、不可读目录、深度/条目/时间上限时
///   标记 `isPartial` 并把原因加入 `incomplete`，`logicalBytes` 为已测下界；
/// - 候选按 `lastModified` 升序（最旧在前），同一时间按目录名升序。
public enum SavedWindowStateAudit {
    public struct Candidate: Identifiable, Equatable, Sendable {
        /// 目录名（通常为 app bundle id）。
        public let id: String
        /// 普通文件逻辑大小合计；部分/超限/失败时为已测下界或 nil（目录不可打开）。
        public let logicalBytes: UInt64?
        public let lastModified: Date?
        /// 统计超限、遇到符号链接、不可读等导致大小只是下界或未知。
        public let isPartial: Bool

        public init(
            id: String,
            logicalBytes: UInt64?,
            lastModified: Date?,
            isPartial: Bool
        ) {
            self.id = id
            self.logicalBytes = logicalBytes
            self.lastModified = lastModified
            self.isPartial = isPartial
        }
    }

    public struct Report: Equatable, Sendable {
        public let candidates: [Candidate]
        /// 检查过的直属子目录数（不含符号链接、普通文件与特殊文件）。
        public let scanned: Int
        public let incomplete: [String]
        public let rootMissing: Bool

        public init(
            candidates: [Candidate],
            scanned: Int,
            incomplete: [String],
            rootMissing: Bool
        ) {
            self.candidates = candidates
            self.scanned = scanned
            self.incomplete = incomplete
            self.rootMissing = rootMissing
        }
    }

    private static let maxDepth = 8
    private static let maxEntriesPerCandidate = 20_000

    /// 生产只读扫描：`~/Library/Saved Application State`。
    public static func local(now: Date = Date(), days: Int = 30) -> Report {
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Saved Application State", isDirectory: true)
        return scan(root: root, now: now, days: days)
    }

    /// 只读扫描指定根目录。`now.timeIntervalSince(lastModified) > days * 86400`
    /// 为候选条件（恰好等于阈值不算）；`days <= 0` 按 0 天处理（mtime 早于 `now`
    /// 即候选）。`limit` 为最多检查的直属子目录数。
    public static func scan(
        root: URL,
        now: Date = Date(),
        days: Int = 30,
        limit: Int = 1000,
        deadlineSeconds: Double = 4
    ) -> Report {
        let rootPath = root.standardizedFileURL.path
        let dirfd = open(
            rootPath,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        )
        if dirfd < 0 {
            let code = errno
            switch code {
            case ENOENT, ENOTDIR:
                return Report(candidates: [], scanned: 0, incomplete: [], rootMissing: true)
            case ELOOP:
                return Report(
                    candidates: [], scanned: 0,
                    incomplete: ["根目录为符号链接，未跟随：\(rootPath)"],
                    rootMissing: true
                )
            default:
                return Report(
                    candidates: [], scanned: 0,
                    incomplete: ["无法读取根目录（\(String(cString: strerror(code)))）：\(rootPath)"],
                    rootMissing: false
                )
            }
        }
        guard let stream = fdopendir(dirfd) else {
            let code = errno
            close(dirfd)
            return Report(
                candidates: [], scanned: 0,
                incomplete: ["无法读取根目录（\(String(cString: strerror(code)))）：\(rootPath)"],
                rootMissing: false
            )
        }
        defer { closedir(stream) }

        let threshold = Double(max(days, 0)) * 86_400
        let dirLimit = max(limit, 0)
        let deadline = ProcessInfo.processInfo.systemUptime + max(deadlineSeconds, 0)
        let streamFD = Darwin.dirfd(stream)

        var scanned = 0
        var candidates: [Candidate] = []
        var incomplete: [String] = []
        var stopAll = false

        while !stopAll {
            if ProcessInfo.processInfo.systemUptime >= deadline {
                incomplete.append("超过时间预算（\(deadlineSeconds) 秒），已停止扫描：\(rootPath)")
                break
            }
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 {
                    incomplete.append("读取目录失败（\(String(cString: strerror(errno)))）：\(rootPath)")
                }
                break
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<dirent>.size) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." { continue }

            let itemPath = childPath(rootPath, name)
            var status = stat()
            guard fstatat(streamFD, name, &status, AT_SYMLINK_NOFOLLOW) == 0 else {
                incomplete.append("无法读取条目：\(itemPath)")
                continue
            }
            switch status.st_mode & S_IFMT {
            case S_IFLNK:
                // 根目录下的符号链接（无论指向目录还是文件）都不跟随。
                incomplete.append("跳过符号链接：\(itemPath)")
            case S_IFDIR:
                if scanned >= dirLimit {
                    incomplete.append("达到目录检查上限（\(dirLimit)），剩余目录未检查：\(rootPath)")
                    stopAll = true
                    break
                }
                scanned += 1
                let modified = date(from: status.st_mtimespec)
                guard now.timeIntervalSince(modified) > threshold else { continue }

                let measured = measure(
                    directoryNamed: name,
                    parentFD: streamFD,
                    path: itemPath,
                    deadline: deadline,
                    deadlineSeconds: deadlineSeconds,
                    incomplete: &incomplete
                )
                candidates.append(Candidate(
                    id: name,
                    logicalBytes: measured.bytes,
                    lastModified: modified,
                    isPartial: measured.partial
                ))
                if measured.deadlineHit { stopAll = true }
            default:
                // 普通文件与特殊文件不是窗口状态目录：静默跳过。
                continue
            }
        }

        candidates.sort { lhs, rhs in
            let left = lhs.lastModified ?? .distantPast
            let right = rhs.lastModified ?? .distantPast
            if left != right { return left < right }
            return lhs.id < rhs.id
        }
        return Report(
            candidates: candidates,
            scanned: scanned,
            incomplete: incomplete,
            rootMissing: false
        )
    }

    private struct Measurement {
        let bytes: UInt64?
        let partial: Bool
        let deadlineHit: Bool
    }

    private static func measure(
        directoryNamed name: String,
        parentFD: Int32,
        path: String,
        deadline: TimeInterval,
        deadlineSeconds: Double,
        incomplete: inout [String]
    ) -> Measurement {
        let fd = openat(
            parentFD, name,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        )
        guard fd >= 0 else {
            let code = errno
            incomplete.append(
                "无法读取候选目录（\(String(cString: strerror(code)))）：\(path)"
            )
            return Measurement(bytes: nil, partial: true, deadlineHit: false)
        }
        guard let stream = fdopendir(fd) else {
            let code = errno
            close(fd)
            incomplete.append(
                "无法读取候选目录（\(String(cString: strerror(code)))）：\(path)"
            )
            return Measurement(bytes: nil, partial: true, deadlineHit: false)
        }

        var entries = maxEntriesPerCandidate
        var total: UInt64 = 0
        var partial = false
        let deadlineHit = walk(
            directory: stream,
            path: path,
            depth: 0,
            entries: &entries,
            total: &total,
            partial: &partial,
            deadline: deadline,
            deadlineSeconds: deadlineSeconds,
            incomplete: &incomplete
        )
        closedir(stream)
        return Measurement(bytes: total, partial: partial || deadlineHit, deadlineHit: deadlineHit)
    }

    /// 递归统计普通文件逻辑大小；不跟随符号链接，遇到任何异常只标记 partial。
    /// 返回 true 表示命中了整体时间预算，调用方应停止后续扫描。
    private static func walk(
        directory stream: UnsafeMutablePointer<DIR>,
        path: String,
        depth: Int,
        entries: inout Int,
        total: inout UInt64,
        partial: inout Bool,
        deadline: TimeInterval,
        deadlineSeconds: Double,
        incomplete: inout [String]
    ) -> Bool {
        let fd = Darwin.dirfd(stream)
        while true {
            if ProcessInfo.processInfo.systemUptime >= deadline {
                partial = true
                incomplete.append("超过时间预算（\(deadlineSeconds) 秒），大小统计不完整：\(path)")
                return true
            }
            if entries <= 0 {
                partial = true
                incomplete.append("超过条目上限（\(maxEntriesPerCandidate)），大小统计不完整：\(path)")
                return false
            }
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 {
                    partial = true
                    incomplete.append("读取目录失败（\(String(cString: strerror(errno)))）：\(path)")
                }
                return false
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<dirent>.size) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." { continue }
            entries -= 1
            let itemPath = childPath(path, name)
            var status = stat()
            guard fstatat(fd, name, &status, AT_SYMLINK_NOFOLLOW) == 0 else {
                partial = true
                incomplete.append("无法读取条目：\(itemPath)")
                continue
            }
            switch status.st_mode & S_IFMT {
            case S_IFLNK:
                // 不读取链接目标，也不计入其大小；该目录的大小只是已测下界。
                partial = true
                incomplete.append("跳过符号链接：\(itemPath)")
            case S_IFDIR:
                if depth >= maxDepth {
                    partial = true
                    incomplete.append("超过目录深度上限（\(maxDepth) 层）：\(itemPath)")
                    continue
                }
                let childFD = openat(
                    fd, name,
                    O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
                )
                guard childFD >= 0 else {
                    let code = errno
                    partial = true
                    incomplete.append(
                        "无法读取目录（\(String(cString: strerror(code)))）：\(itemPath)"
                    )
                    continue
                }
                guard let childStream = fdopendir(childFD) else {
                    partial = true
                    incomplete.append("无法读取目录：\(itemPath)")
                    close(childFD)
                    continue
                }
                let hitDeadline = walk(
                    directory: childStream,
                    path: itemPath,
                    depth: depth + 1,
                    entries: &entries,
                    total: &total,
                    partial: &partial,
                    deadline: deadline,
                    deadlineSeconds: deadlineSeconds,
                    incomplete: &incomplete
                )
                closedir(childStream)
                if hitDeadline { return true }
            case S_IFREG:
                if status.st_size > 0 { total += UInt64(status.st_size) }
            default:
                continue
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
