import Darwin
import Foundation

/// F133 · 已卸载工具残留只读候选检查。
///
/// 固定已知工具与数据路径（均相对 home）：
/// - Claude Code：`.claude`；安装证据为二进制 `claude`（默认查找 `.local/bin`、`/opt/homebrew/bin`、`/usr/local/bin`）
/// - Claude Desktop：`Library/Application Support/Claude`；安装证据为 `Claude.app`（`~/Applications`、`/Applications`）
/// - Codex：`.codex`；安装证据为 `Codex.app` 与二进制 `codex`
/// - Cursor：`Library/Application Support/Cursor` 与 `.cursor`（各自独立条目）；安装证据为 `Cursor.app` 与二进制 `cursor`
/// - OpenCode：`.config/opencode`；安装证据为二进制 `opencode`
/// - Ollama：`.ollama`；安装证据为 `Ollama.app` 与二进制 `ollama`
///
/// 安全边界：
/// - 当某个数据路径存在、而该工具所有固定安装证据都不存在时，才列出该数据路径候选；
///   按固定路径未发现安装证据不等于已卸载或可安全删除，本检查只读、不删除、不修改；
/// - 安装证据只用 `stat` 检查固定文件名是否存在（不检查可执行位、不读取也不执行程序）；
///   证据探测返回非“缺失”错误时视为无法核验，不据此列入候选并记入 `incomplete`；
/// - 数据路径逐层用 `O_NOFOLLOW`/`fstatat(AT_SYMLINK_NOFOLLOW)` 检查，符号链接不跟随、
///   不读取目标并记入 `incomplete`；普通文件或目录都算数据存在；
/// - 只读取元数据，绝不读取文件内容；目录递归只统计普通文件逻辑大小与最新 mtime，
///   遇链接、特殊文件、不可读、深度（32 层）、全扫描共享条目上限或时间预算时标记
///   `isPartial` 并保留已测下界；诊断信息只使用相对路径。
public enum AIUninstalledResidueAudit {
    public struct Residue: Identifiable, Equatable, Sendable {
        /// `tool.id + "|" + 相对 home 数据路径`，稳定唯一。
        public let id: String
        /// 工具展示名。
        public let tool: String
        /// 相对 home 的数据路径，如 `.claude`、`Library/Application Support/Cursor`。
        public let dataPath: String
        /// 文件为 `st_size`；目录为普通文件逻辑大小下界；目录无法打开时为 nil。
        public let logicalBytes: UInt64?
        public let isPartial: Bool
        public let lastModified: Date?

        public init(
            id: String,
            tool: String,
            dataPath: String,
            logicalBytes: UInt64?,
            isPartial: Bool,
            lastModified: Date?
        ) {
            self.id = id
            self.tool = tool
            self.dataPath = dataPath
            self.logicalBytes = logicalBytes
            self.isPartial = isPartial
            self.lastModified = lastModified
        }
    }

    public struct Report: Equatable, Sendable {
        /// 存在的候选数据路径，按固定工具顺序与声明的数据路径顺序返回。
        public let residues: [Residue]
        /// 评估的固定已知工具规格数量（共 6 个，含没有数据的工具）；
        /// 主目录不存在/不是目录时仍按 6 个工具评估为无数据；时间预算在开始前耗尽、
        /// 主目录为符号链接或无法读取时为已开始评估的工具数（可能为 0）。
        public let checkedTools: Int
        public let incomplete: [String]

        public init(residues: [Residue], checkedTools: Int, incomplete: [String]) {
            self.residues = residues
            self.checkedTools = checkedTools
            self.incomplete = incomplete
        }
    }

    private struct ToolSpec: Sendable {
        let id: String
        let name: String
        let dataPaths: [String]
        let appNames: [String]
        let binaryNames: [String]
    }

    /// 固定工具规格。顺序即报告稳定顺序；新增或调整工具只改这里并保持注释同步。
    private static let tools: [ToolSpec] = [
        ToolSpec(
            id: "claude-code",
            name: "Claude Code",
            dataPaths: [".claude"],
            appNames: [],
            binaryNames: ["claude"]
        ),
        ToolSpec(
            id: "claude-desktop",
            name: "Claude Desktop",
            dataPaths: ["Library/Application Support/Claude"],
            appNames: ["Claude"],
            binaryNames: []
        ),
        ToolSpec(
            id: "codex",
            name: "Codex",
            dataPaths: [".codex"],
            appNames: ["Codex"],
            binaryNames: ["codex"]
        ),
        ToolSpec(
            id: "cursor",
            name: "Cursor",
            dataPaths: ["Library/Application Support/Cursor", ".cursor"],
            appNames: ["Cursor"],
            binaryNames: ["cursor"]
        ),
        ToolSpec(
            id: "opencode",
            name: "OpenCode",
            dataPaths: [".config/opencode"],
            appNames: [],
            binaryNames: ["opencode"]
        ),
        ToolSpec(
            id: "ollama",
            name: "Ollama",
            dataPaths: [".ollama"],
            appNames: ["Ollama"],
            binaryNames: ["ollama"]
        )
    ]

    private static let maxDepth = 32
    private static let maxNotes = 64

    /// 生产只读检查：home 为当前用户主目录，应用与命令目录使用默认固定路径。
    public static func local() -> Report {
        scan(home: FileManager.default.homeDirectoryForCurrentUser)
    }

    /// 只读检查指定 home。`applicationDirs` 为 nil 时使用 `[home/Applications, /Applications]`；
    /// `binaryDirs` 为 nil 时使用 `[home/.local/bin, /opt/homebrew/bin, /usr/local/bin]`；
    /// 测试应传入临时目录数组以完全隔离宿主。`deadlineSeconds` 为整体时间预算（秒），
    /// `entryLimit` 为所有目录递归共享的条目检查上限。
    public static func scan(
        home: URL,
        applicationDirs: [URL]? = nil,
        binaryDirs: [URL]? = nil,
        deadlineSeconds: Double = 4,
        entryLimit: Int = 20000
    ) -> Report {
        guard home.isFileURL else {
            return Report(residues: [], checkedTools: 0, incomplete: ["主目录路径无效，未检查"])
        }
        let resolvedApplicationDirs = applicationDirs ?? [
            home.appendingPathComponent("Applications", isDirectory: true),
            URL(fileURLWithPath: "/Applications", isDirectory: true)
        ]
        let resolvedBinaryDirs = binaryDirs ?? [
            home.appendingPathComponent(".local/bin", isDirectory: true),
            URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true),
            URL(fileURLWithPath: "/usr/local/bin", isDirectory: true)
        ]

        let homePath = home.standardizedFileURL.path
        var homeStatus = stat()
        if lstat(homePath, &homeStatus) != 0 {
            let code = errno
            if code == ENOENT || code == ENOTDIR {
                // 主目录不存在：所有固定数据路径都不存在，固定工具仍全部计为已评估。
                return Report(residues: [], checkedTools: tools.count, incomplete: [])
            }
            return Report(
                residues: [],
                checkedTools: 0,
                incomplete: ["无法读取主目录（\(String(cString: strerror(code)))）"]
            )
        }
        let homeKind = homeStatus.st_mode & S_IFMT
        if homeKind == S_IFLNK {
            return Report(residues: [], checkedTools: 0, incomplete: ["主目录为符号链接，未跟随"])
        }
        guard homeKind == S_IFDIR else {
            return Report(residues: [], checkedTools: tools.count, incomplete: [])
        }
        let homeFD = open(homePath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if homeFD < 0 {
            let code = errno
            switch code {
            case ENOENT, ENOTDIR:
                return Report(residues: [], checkedTools: tools.count, incomplete: [])
            case ELOOP:
                return Report(residues: [], checkedTools: 0, incomplete: ["主目录为符号链接，未跟随"])
            default:
                return Report(
                    residues: [],
                    checkedTools: 0,
                    incomplete: ["无法读取主目录（\(String(cString: strerror(code)))）"]
                )
            }
        }
        defer { close(homeFD) }

        let limit = max(entryLimit, 0)
        var state = ScanState(
            deadline: ProcessInfo.processInfo.systemUptime + max(deadlineSeconds, 0),
            deadlineSeconds: deadlineSeconds,
            entryLimit: limit,
            entriesRemaining: limit
        )
        var residues: [Residue] = []
        var checkedTools = 0

        for tool in tools {
            if currentTaskCancelled() {
                state.note("检查已取消")
                break
            }
            if ProcessInfo.processInfo.systemUptime >= state.deadline {
                state.note("超过时间预算（\(deadlineSeconds) 秒），已停止检查")
                break
            }
            checkedTools += 1

            var found: [FoundData] = []
            var stoppedDuringTool = false
            for dataPath in tool.dataPaths {
                if state.stopped { stoppedDuringTool = true; break }
                if currentTaskCancelled() {
                    state.note("检查已取消")
                    state.stopped = true
                    stoppedDuringTool = true
                    break
                }
                if ProcessInfo.processInfo.systemUptime >= state.deadline {
                    state.note("超过时间预算（\(deadlineSeconds) 秒），已停止检查")
                    state.stopped = true
                    stoppedDuringTool = true
                    break
                }
                switch measure(dataPath: dataPath, homeFD: homeFD, state: &state) {
                case .absent, .skipped:
                    break
                case .found(let bytes, let partial, let modified):
                    found.append(FoundData(
                        dataPath: dataPath,
                        logicalBytes: bytes,
                        isPartial: partial,
                        lastModified: modified
                    ))
                }
                if state.stopped { stoppedDuringTool = true }
            }

            if !found.isEmpty {
                // 安装证据只做固定路径 stat；即使目录测量因预算停止也仍可完成这一小步。
                switch evidenceState(
                    tool: tool,
                    applicationDirs: resolvedApplicationDirs,
                    binaryDirs: resolvedBinaryDirs
                ) {
                case .present:
                    break
                case .unverified:
                    state.note("无法核验安装证据：\(tool.name)")
                case .absent:
                    for item in found {
                        residues.append(Residue(
                            id: tool.id + "|" + item.dataPath,
                            tool: tool.name,
                            dataPath: item.dataPath,
                            logicalBytes: item.logicalBytes,
                            isPartial: item.isPartial,
                            lastModified: item.lastModified
                        ))
                    }
                }
            }
            if stoppedDuringTool { break }
        }

        return Report(residues: residues, checkedTools: checkedTools, incomplete: state.notes)
    }

    // MARK: - Data path metadata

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

    private struct FoundData {
        let dataPath: String
        let logicalBytes: UInt64?
        let isPartial: Bool
        let lastModified: Date?
    }

    private enum MeasureOutcome {
        case absent
        case skipped
        case found(logicalBytes: UInt64?, isPartial: Bool, lastModified: Date?)
    }

    private static func measure(
        dataPath: String,
        homeFD: Int32,
        state: inout ScanState
    ) -> MeasureOutcome {
        let components = dataPath.split(separator: "/").map(String.init)
        guard let last = components.last else { return .absent }

        var currentFD = homeFD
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
                    return .absent
                case ENOTDIR:
                    // 中间项不是目录：若它是符号链接则记入不完整，否则按路径不存在跳过。
                    var componentStatus = stat()
                    if fstatat(currentFD, component, &componentStatus, AT_SYMLINK_NOFOLLOW) == 0,
                       (componentStatus.st_mode & S_IFMT) == S_IFLNK {
                        state.note("跳过符号链接：\(prefix)")
                        return .skipped
                    }
                    return .absent
                case ELOOP:
                    state.note("跳过符号链接：\(prefix)")
                default:
                    state.note("无法读取目录（\(String(cString: strerror(code)))）：\(prefix)")
                }
                return .skipped
            }
            if ownedFD >= 0 { close(ownedFD) }
            ownedFD = next
            currentFD = next
        }

        var status = stat()
        if fstatat(currentFD, last, &status, AT_SYMLINK_NOFOLLOW) != 0 {
            let code = errno
            if code == ENOENT || code == ENOTDIR {
                return .absent
            }
            state.note("无法读取条目元数据（\(String(cString: strerror(code)))）：\(dataPath)")
            return .skipped
        }

        let kind = status.st_mode & S_IFMT
        let entryModified = date(from: status.st_mtimespec)
        switch kind {
        case S_IFLNK:
            state.note("跳过符号链接：\(dataPath)")
            return .skipped
        case S_IFREG:
            let size = status.st_size > 0 ? UInt64(status.st_size) : 0
            return .found(logicalBytes: size, isPartial: false, lastModified: entryModified)
        case S_IFDIR:
            return measureDirectory(
                dataPath: dataPath,
                last: last,
                parentFD: currentFD,
                directoryModified: entryModified,
                state: &state
            )
        default:
            state.note("跳过特殊文件：\(dataPath)")
            return .skipped
        }
    }

    private static func measureDirectory(
        dataPath: String,
        last: String,
        parentFD: Int32,
        directoryModified: Date,
        state: inout ScanState
    ) -> MeasureOutcome {
        let dirFD = openat(
            parentFD, last,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        )
        guard dirFD >= 0 else {
            let code = errno
            state.note("无法读取目录（\(String(cString: strerror(code)))）：\(dataPath)")
            return .found(logicalBytes: nil, isPartial: true, lastModified: directoryModified)
        }
        var opened = stat()
        guard fstat(dirFD, &opened) == 0, (opened.st_mode & S_IFMT) == S_IFDIR else {
            close(dirFD)
            state.note("无法读取目录元数据：\(dataPath)")
            return .found(logicalBytes: nil, isPartial: true, lastModified: directoryModified)
        }
        guard let stream = fdopendir(dirFD) else {
            close(dirFD)
            state.note("无法读取目录：\(dataPath)")
            return .found(logicalBytes: nil, isPartial: true, lastModified: directoryModified)
        }

        var measurement = DirectoryMeasurement()
        let outcome = walk(
            directory: stream,
            path: dataPath,
            depth: 0,
            state: &state,
            measurement: &measurement
        )
        closedir(stream)
        if outcome == .deadline || outcome == .cancelled {
            state.stopped = true
        }
        return .found(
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

    // MARK: - Installation evidence (stat only)

    private enum EvidenceProbe {
        case present
        case absent
        case unverified
    }

    private static func evidenceState(
        tool: ToolSpec,
        applicationDirs: [URL],
        binaryDirs: [URL]
    ) -> EvidenceProbe {
        var sawUnverified = false
        for appName in tool.appNames {
            for dir in applicationDirs {
                switch probe(dir.appendingPathComponent(appName + ".app", isDirectory: true)) {
                case .present:
                    return .present
                case .unverified:
                    sawUnverified = true
                case .absent:
                    continue
                }
            }
        }
        for binaryName in tool.binaryNames {
            for dir in binaryDirs {
                switch probe(dir.appendingPathComponent(binaryName)) {
                case .present:
                    return .present
                case .unverified:
                    sawUnverified = true
                case .absent:
                    continue
                }
            }
        }
        return sawUnverified ? .unverified : .absent
    }

    /// 只做一次跟随链接的 `stat`（安装证据常为指向真实程序的符号链接）；
    /// 断链或目标不存在视为缺失，权限等其他错误视为无法核验，绝不执行程序。
    private static func probe(_ url: URL) -> EvidenceProbe {
        guard url.isFileURL else { return .unverified }
        var info = stat()
        let result = url.path.withCString { stat($0, &info) }
        if result == 0 { return .present }
        switch errno {
        case ENOENT, ENOTDIR:
            return .absent
        default:
            return .unverified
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
