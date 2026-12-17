import Darwin
import Foundation

/// F017 / F137 / F138 · AI worktree 只读保留判定。
///
/// 扫描范围（本批保守范围，与界面说明一致）：
/// - 只检查固定 home 容器 `.claude/worktrees`、`.codex/worktrees`、`.t3/worktrees`
///   （按此顺序）。容器缺失静默跳过；容器是符号链接或非目录时不跟随，并记入
///   `incomplete`。项目目录内的 `.claude/worktrees` 尚未接入本批扫描。
/// - 容器直属子项只处理真实目录（`fstatat(..., AT_SYMLINK_NOFOLLOW)` 后再用
///   `openat(..., O_NOFOLLOW)` 打开并核对 dev/ino）。符号链接、普通文件和特殊
///   文件跳过并记入 `incomplete`，绝不跟随链接，也不递归查找嵌套 worktree。
/// - 每个候选目录只检查 `.git` 与 `.gitmodules` 的 lstat 元数据；未发现 `.git`
///   的目录列入报告并标记 `unknown("未发现 Git 元数据")`。
/// - `.git` 为普通文件（linked worktree）时，安全读取前 64 KB 解析第一行
///   `gitdir: <path>`；只在该 gitdir（必须位于扫描 root 内）检查 `locked` 的
///   lstat 类型，不读取 `locked` 内容。gitdir 超出扫描 root 或格式异常视为未知，
///   不访问外部路径；路径本身不会出现在报告或界面中。
/// - `.gitmodules` 只判断是否为普通文件，不读取内容、不运行 submodule 命令；
///   符号链接或其他类型不跟随，记为 `hasSubmoduleConfig = false` 并附带 unknown 原因。
/// - 找不到可用 git 可执行文件时，需要通过 Git 核验的 worktree 记为
///   `unknown("未找到可用的 git")`，不崩溃，也不把缺失当作 clean。
/// - Git 命令只使用只读子命令：`status --porcelain=v1 -z --untracked-files=all`、
///   `for-each-ref --count=1 --format=%(refname) refs/remotes`、
///   `rev-list --count --no-merges HEAD --not --remotes` 和 `log -1 --format=%ct`。
///   所有真实调用都带 `-c core.fsmonitor=false` 与隔离环境（禁用系统/全局配置、
///   可选锁、终端提示与 lazy fetch），逐条 1.5 秒超时、整体 deadline 预算、
///   输出上限（status 2 MB，其余元数据 64 KB）；不执行 fetch/gc/checkout/reset/
///   clean/commit/worktree remove/prune 等会写入或触网命令。
/// - 取消与整体超时映射为 `unknown("检查已取消")` / `unknown("检查超时")`，不抛错。
/// - 本审计全程只读：不移动、不删除、不修改任何 worktree、分支或提交。
///
/// 候选口径：
/// - `isIdleCandidate`：`state == .ready` 且最近提交时间已知，并且
///   `now.timeIntervalSince(lastActivity) > Double(max(0, idleDays)) * 86400`
///   （严格超过；恰好等于阈值不算；`idleDays <= 0` 按 0 天处理）。有未提交改动
///   仍可成为闲置候选，但 `retentionNotes` 必须列出保留理由；未知状态或无提交
///   时间不列为候选。
/// - `isCompletedCandidate`：`state == .ready`、无已跟踪未提交改动、无仅本地
///   文件、独有提交数为 0、未锁定且无子模块配置。任何未知、缺失、锁定或子模块
///   配置都不算已完成候选。
/// - `lastActivity` 仅为 Git 最近提交时间（`%ct`），不是文件实时修改时间；
///   无远端引用时 `uniqueCommitCount` 为 nil 而不是把全部本地历史算作独有。
public enum AIWorktreeAudit {
    public enum State: Equatable, Sendable {
        case ready
        /// 不可核验原因（中文简短）；多个原因按固定顺序以“；”连接。
        case unknown(String)
    }

    public struct Worktree: Identifiable, Equatable, Sendable {
        /// 相对扫描 root 的容器/目录路径（如 `.claude/worktrees/feature-a`）。
        public let id: String
        /// 相对扫描 root 的容器路径（如 `.claude/worktrees`）。
        public let container: String
        /// 工作树目录名。
        public let name: String
        /// 相对扫描 root 路径（不包含绝对 root 或私有绝对路径）。
        public let path: String
        /// `.git` 为普通文件（linked worktree）而非目录。
        public let isLinkedWorktree: Bool
        /// `gitdir/locked` 为普通文件时为 true；无法解析时为 false 并附带 unknown 原因。
        public let isLocked: Bool
        /// worktree 根下存在普通 `.gitmodules` 文件（仅表示存在配置，未展开校验）。
        public let hasSubmoduleConfig: Bool
        /// nil = 未知；true = 有已跟踪文件的未提交改动（含暂存/未暂存）。
        public let hasTrackedChanges: Bool?
        /// nil = 未知；true = 有未跟踪/仅本地文件（status `??`）。
        public let hasLocalOnlyFiles: Bool?
        /// nil = 未知；相对远端引用的独有提交数（无远端引用时为未知）。
        public let uniqueCommitCount: Int?
        /// Git 最近提交时间（无记录或核验失败为 nil）。
        public let lastActivity: Date?
        public let state: State
        /// F017 保留理由摘要，稳定顺序中文；只陈述已测事实，不给出笼统删除建议。
        public let retentionNotes: [String]
        public let isIdleCandidate: Bool
        public let isCompletedCandidate: Bool

        public init(
            id: String,
            container: String,
            name: String,
            path: String,
            isLinkedWorktree: Bool,
            isLocked: Bool,
            hasSubmoduleConfig: Bool,
            hasTrackedChanges: Bool?,
            hasLocalOnlyFiles: Bool?,
            uniqueCommitCount: Int?,
            lastActivity: Date?,
            state: State,
            retentionNotes: [String],
            isIdleCandidate: Bool,
            isCompletedCandidate: Bool
        ) {
            self.id = id
            self.container = container
            self.name = name
            self.path = path
            self.isLinkedWorktree = isLinkedWorktree
            self.isLocked = isLocked
            self.hasSubmoduleConfig = hasSubmoduleConfig
            self.hasTrackedChanges = hasTrackedChanges
            self.hasLocalOnlyFiles = hasLocalOnlyFiles
            self.uniqueCommitCount = uniqueCommitCount
            self.lastActivity = lastActivity
            self.state = state
            self.retentionNotes = retentionNotes
            self.isIdleCandidate = isIdleCandidate
            self.isCompletedCandidate = isCompletedCandidate
        }
    }

    public struct Report: Equatable, Sendable {
        /// 固定顺序：固定容器顺序 + 容器内目录名升序。
        public let worktrees: [Worktree]
        /// 实际存在并打开的容器相对路径，按固定容器顺序。
        public let containersChecked: [String]
        /// 扫描或核验不完整说明；只含相对路径/原因，不含绝对路径、stderr 或命令原文。
        public let incomplete: [String]
        public let checkedAt: Date
        /// 归一化后的闲置阈值天数（`idleDays <= 0` 记录为 0）。
        public let idleDays: Int

        public init(
            worktrees: [Worktree],
            containersChecked: [String],
            incomplete: [String],
            checkedAt: Date,
            idleDays: Int
        ) {
            self.worktrees = worktrees
            self.containersChecked = containersChecked
            self.incomplete = incomplete
            self.checkedAt = checkedAt
            self.idleDays = idleDays
        }
    }

    /// 测试注入的只读 Git 命令 runner。生产实现调用 ``BoundedReadCommand.run``。
    typealias CommandRunner = @Sendable (
        _ executable: URL,
        _ arguments: [String],
        _ timeout: TimeInterval,
        _ cap: UInt64,
        _ environment: [String]
    ) async throws -> BoundedReadCommand.Result

    /// 固定扫描容器（顺序即报告顺序）。项目内 `.claude/worktrees` 不在本批范围。
    static let defaultContainers = [".claude/worktrees", ".codex/worktrees", ".t3/worktrees"]

    private static let perCommandTimeout: TimeInterval = 1.5
    private static let statusCap: UInt64 = 2 * 1024 * 1024
    private static let metadataCap: UInt64 = 64 * 1024
    private static let maxGitFileBytes = 64 * 1024
    private static let maxEntriesPerContainer = 512
    private static let maxWorktrees = 128
    private static let maxIncompleteNotes = 64

    /// 只读 Git 调用共用的隔离环境；不继承宿主 Git 配置，也不触发网络或锁写入。
    private static let gitEnvironment = [
        "GIT_CONFIG_NOSYSTEM=1",
        "GIT_CONFIG_GLOBAL=/dev/null",
        "GIT_OPTIONAL_LOCKS=0",
        "GIT_TERMINAL_PROMPT=0",
        "GIT_NO_LAZY_FETCH=1"
    ]

    /// 生产入口：只读扫描当前用户 home 下固定的三个 worktree 容器。
    public static func local(
        idleDays: Int = 30,
        now: Date = Date(),
        deadlineSeconds: Double = 8
    ) async -> Report {
        let deadline = ProcessInfo.processInfo.systemUptime + max(0, deadlineSeconds)
        let home = FileManager.default.homeDirectoryForCurrentUser
        let git = await resolveGitBinary(deadline: deadline)
        return await scanAtDeadline(
            root: home,
            containers: defaultContainers,
            idleDays: idleDays,
            now: now,
            deadline: deadline,
            gitExecutable: git,
            runner: productionRunner(deadline: deadline)
        )
    }

    /// 测试注入入口：root、容器列表与只读 Git runner 全部由调用方提供；不访问真实
    /// HOME，也不启动真实 git。
    static func scan(
        root: URL,
        containers: [String] = defaultContainers,
        idleDays: Int = 30,
        now: Date = Date(),
        deadlineSeconds: Double = 8,
        gitExecutable: URL?,
        runner: @escaping CommandRunner
    ) async -> Report {
        let deadline = ProcessInfo.processInfo.systemUptime + max(0, deadlineSeconds)
        return await scanAtDeadline(
            root: root,
            containers: containers,
            idleDays: idleDays,
            now: now,
            deadline: deadline,
            gitExecutable: gitExecutable,
            runner: runner
        )
    }

    private static func productionRunner(deadline: TimeInterval) -> CommandRunner {
        { executable, arguments, timeout, cap, environment in
            try await BoundedReadCommand.run(
                executable,
                arguments: arguments,
                timeout: timeout,
                scanDeadline: deadline,
                cap: cap,
                environment: environment
            )
        }
    }

    // MARK: - Scan orchestration

    private enum StopReason: Equatable {
        case cancelled
        case deadline
    }

    private struct DirectoryEntry {
        let name: String
        let type: mode_t
        let device: dev_t
        let inode: ino_t
    }

    private struct ContainerScanResult {
        var worktrees: [Worktree] = []
        var checkedContainer: String?
        var incomplete: [String] = []
        var stop: StopReason?
    }

    private struct AuditOutcome {
        let worktree: Worktree
        let stop: StopReason?
    }

    private static func scanAtDeadline(
        root: URL,
        containers: [String],
        idleDays: Int,
        now: Date,
        deadline: TimeInterval,
        gitExecutable: URL?,
        runner: @escaping CommandRunner
    ) async -> Report {
        let effectiveIdleDays = max(0, idleDays)
        var worktrees: [Worktree] = []
        var containersChecked: [String] = []
        var incomplete: [String] = []

        func appendIncomplete(_ note: String) {
            guard incomplete.count < maxIncompleteNotes, !incomplete.contains(note) else { return }
            incomplete.append(note)
        }

        var seenContainers = Set<String>()
        var orderedContainers: [(path: String, components: [String])] = []
        for container in containers {
            guard let components = normalizedContainerComponents(container) else {
                appendIncomplete("跳过无效容器路径")
                continue
            }
            let normalized = components.joined(separator: "/")
            guard seenContainers.insert(normalized).inserted else { continue }
            orderedContainers.append((normalized, components))
        }
        let containerOrder = Dictionary(uniqueKeysWithValues: orderedContainers.enumerated().map {
            ($0.element.path, $0.offset)
        })

        func makeReport() -> Report {
            let sorted = worktrees.sorted { lhs, rhs in
                let left = containerOrder[lhs.container] ?? Int.max
                let right = containerOrder[rhs.container] ?? Int.max
                if left != right { return left < right }
                return lhs.name < rhs.name
            }
            return Report(
                worktrees: sorted,
                containersChecked: containersChecked,
                incomplete: incomplete,
                checkedAt: now,
                idleDays: effectiveIdleDays
            )
        }

        guard root.isFileURL, let rootPath = lexicalAbsolutePath(root.path) else {
            appendIncomplete("根目录路径无效，未检查 AI worktree")
            return makeReport()
        }
        if Task.isCancelled {
            appendIncomplete("检查已取消，未检查 AI worktree")
            return makeReport()
        }
        guard ProcessInfo.processInfo.systemUptime < deadline else {
            appendIncomplete("检查超时，未检查 AI worktree")
            return makeReport()
        }

        let rootFD = rootPath.withCString {
            Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        }
        guard rootFD >= 0 else {
            appendIncomplete("根目录不可用，未检查 AI worktree")
            return makeReport()
        }
        defer { close(rootFD) }
        var rootInfo = stat()
        guard fstat(rootFD, &rootInfo) == 0, (rootInfo.st_mode & S_IFMT) == S_IFDIR else {
            appendIncomplete("根目录不可用，未检查 AI worktree")
            return makeReport()
        }

        containerLoop: for container in orderedContainers {
            if Task.isCancelled {
                appendIncomplete("检查已取消，部分工作树未检查")
                break containerLoop
            }
            if ProcessInfo.processInfo.systemUptime >= deadline {
                appendIncomplete("检查超时，部分工作树未检查")
                break containerLoop
            }
            if worktrees.count >= maxWorktrees {
                appendIncomplete("达到工作树数量上限，部分条目未检查")
                break containerLoop
            }

            let result = await scanContainer(
                container: container.path,
                components: container.components,
                rootFD: rootFD,
                rootPath: rootPath,
                idleDays: effectiveIdleDays,
                now: now,
                deadline: deadline,
                remainingWorktreeSlots: max(0, maxWorktrees - worktrees.count),
                gitExecutable: gitExecutable,
                runner: runner
            )
            if let checked = result.checkedContainer {
                containersChecked.append(checked)
            }
            worktrees.append(contentsOf: result.worktrees)
            for note in result.incomplete {
                appendIncomplete(note)
            }
            if let stop = result.stop {
                appendIncomplete(stop == .cancelled ? "检查已取消，部分工作树未检查" : "检查超时，部分工作树未检查")
                break containerLoop
            }
        }

        return makeReport()
    }

    private static func normalizedContainerComponents(_ container: String) -> [String]? {
        guard !container.isEmpty, !container.hasPrefix("/"), !container.utf8.contains(0) else {
            return nil
        }
        let parts = container.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            return nil
        }
        return parts
    }

    private static func scanContainer(
        container: String,
        components: [String],
        rootFD: Int32,
        rootPath: String,
        idleDays: Int,
        now: Date,
        deadline: TimeInterval,
        remainingWorktreeSlots: Int,
        gitExecutable: URL?,
        runner: @escaping CommandRunner
    ) async -> ContainerScanResult {
        var result = ContainerScanResult()
        let openResult = openRelativeDirectory(rootFD: rootFD, components: components)
        let containerFD: Int32
        switch openResult {
        case .missing:
            return result
        case .invalid(let reason):
            result.incomplete.append("\(container)：\(reason)")
            return result
        case .opened(let fd):
            containerFD = fd
        }
        defer { close(containerFD) }
        result.checkedContainer = container

        let copy = Darwin.dup(containerFD)
        guard copy >= 0 else {
            result.incomplete.append("\(container)：无法读取目录")
            return result
        }
        guard let dir = fdopendir(copy) else {
            close(copy)
            result.incomplete.append("\(container)：无法读取目录")
            return result
        }

        var entries: [DirectoryEntry] = []
        var listStop: StopReason?
        var listIncomplete: [String] = []
        func appendListNote(_ note: String) {
            guard listIncomplete.count < maxIncompleteNotes, !listIncomplete.contains(note) else { return }
            listIncomplete.append(note)
        }

        while true {
            if Task.isCancelled {
                listStop = .cancelled
                break
            }
            if ProcessInfo.processInfo.systemUptime >= deadline {
                listStop = .deadline
                break
            }
            errno = 0
            guard let dirent = readdir(dir) else {
                if errno != 0 { appendListNote("\(container)：部分条目无法读取") }
                break
            }
            let name = entryName(dirent)
            if name == "." || name == ".." { continue }
            if entries.count >= maxEntriesPerContainer {
                appendListNote("\(container)：达到条目上限，部分条目未检查")
                break
            }
            var info = stat()
            let rc = name.withCString { fstatat(containerFD, $0, &info, AT_SYMLINK_NOFOLLOW) }
            guard rc == 0 else {
                let code = errno
                if code == ENOENT { continue }
                appendListNote("\(container)/\(name)：无法读取元数据，已跳过")
                continue
            }
            entries.append(DirectoryEntry(
                name: name,
                type: info.st_mode & S_IFMT,
                device: info.st_dev,
                inode: info.st_ino
            ))
        }
        closedir(dir)
        result.incomplete.append(contentsOf: listIncomplete)
        if let listStop {
            result.stop = listStop
            return result
        }

        entries.sort { $0.name < $1.name }
        entryLoop: for entry in entries {
            if Task.isCancelled {
                result.stop = .cancelled
                break entryLoop
            }
            if ProcessInfo.processInfo.systemUptime >= deadline {
                result.stop = .deadline
                break entryLoop
            }
            let relative = container + "/" + entry.name
            if entry.type == S_IFLNK {
                result.incomplete.append("\(relative)：符号链接，未跟随")
                continue
            }
            guard entry.type == S_IFDIR else {
                result.incomplete.append("\(relative)：不是真实目录，已跳过")
                continue
            }
            guard result.worktrees.count < remainingWorktreeSlots else {
                result.incomplete.append("达到工作树数量上限，部分条目未检查")
                break entryLoop
            }
            let childFD = entry.name.withCString {
                openat(containerFD, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            }
            guard childFD >= 0 else {
                result.incomplete.append("\(relative)：无法打开目录，已跳过")
                continue
            }
            var openedInfo = stat()
            let matches = fstat(childFD, &openedInfo) == 0
                && (openedInfo.st_mode & S_IFMT) == S_IFDIR
                && openedInfo.st_dev == entry.device
                && openedInfo.st_ino == entry.inode
            guard matches else {
                close(childFD)
                result.incomplete.append("\(relative)：目录已变化，已跳过")
                continue
            }
            let outcome = await auditWorktree(
                rootFD: rootFD,
                rootPath: rootPath,
                container: container,
                name: entry.name,
                worktreeFD: childFD,
                idleDays: idleDays,
                now: now,
                deadline: deadline,
                gitExecutable: gitExecutable,
                runner: runner
            )
            close(childFD)
            result.worktrees.append(outcome.worktree)
            if let stop = outcome.stop {
                result.stop = stop
                break entryLoop
            }
        }
        return result
    }

    // MARK: - Per-worktree read-only audit

    private static func auditWorktree(
        rootFD: Int32,
        rootPath: String,
        container: String,
        name: String,
        worktreeFD: Int32,
        idleDays: Int,
        now: Date,
        deadline: TimeInterval,
        gitExecutable: URL?,
        runner: @escaping CommandRunner
    ) async -> AuditOutcome {
        let relativePath = container + "/" + name
        let worktreePath = joinAbsolute(rootPath: rootPath, relative: relativePath)
        var isLinkedWorktree = false
        var isLocked = false
        var hasSubmoduleConfig = false
        var hasTrackedChanges: Bool?
        var hasLocalOnlyFiles: Bool?
        var uniqueCommitCount: Int?
        var lastActivity: Date?
        var reasons: [String] = []
        var stop: StopReason?

        func addReason(_ reason: String) {
            if !reasons.contains(reason) { reasons.append(reason) }
        }

        if Task.isCancelled {
            stop = .cancelled
        }

        var gitProbeAllowed = false
        if stop == nil {
            var gitInfo = stat()
            let rc = ".git".withCString { fstatat(worktreeFD, $0, &gitInfo, AT_SYMLINK_NOFOLLOW) }
            if rc != 0 {
                let code = errno
                if code == ENOENT || code == ENOTDIR {
                    addReason("未发现 Git 元数据")
                } else {
                    addReason("无法读取 Git 元数据")
                }
            } else {
                let type = gitInfo.st_mode & S_IFMT
                if type == S_IFDIR {
                    isLinkedWorktree = false
                    isLocked = false
                    gitProbeAllowed = true
                } else if type == S_IFREG {
                    isLinkedWorktree = true
                    gitProbeAllowed = true
                    switch inspectLock(
                        worktreeFD: worktreeFD,
                        worktreePath: worktreePath,
                        rootFD: rootFD,
                        rootPath: rootPath,
                        gitInfo: gitInfo
                    ) {
                    case .resolved(let locked):
                        isLocked = locked
                    case .unknown(let reason):
                        isLocked = false
                        addReason(reason)
                    }
                } else if type == S_IFLNK {
                    addReason(".git 为符号链接，未跟随")
                } else {
                    addReason("Git 元数据不是目录或普通文件")
                }
            }
        }

        if stop == nil {
            var modulesInfo = stat()
            let rc = ".gitmodules".withCString {
                fstatat(worktreeFD, $0, &modulesInfo, AT_SYMLINK_NOFOLLOW)
            }
            if rc == 0 {
                let type = modulesInfo.st_mode & S_IFMT
                if type == S_IFREG {
                    hasSubmoduleConfig = true
                } else if type == S_IFLNK {
                    addReason("子模块配置为符号链接，未跟随")
                } else {
                    addReason("子模块配置不是普通文件")
                }
            } else {
                let code = errno
                if code != ENOENT && code != ENOTDIR {
                    addReason("无法核验子模块配置")
                }
            }
        }

        if stop == nil && gitProbeAllowed {
            if let git = gitExecutable {
                let baseArguments = ["--no-pager", "-c", "core.fsmonitor=false", "-C", worktreePath]

                let statusOutcome = await runGit(
                    git,
                    baseArguments + ["status", "--porcelain=v1", "-z", "--untracked-files=all"],
                    cap: statusCap,
                    deadline: deadline,
                    runner: runner
                )
                switch statusOutcome {
                case .result(let result):
                    if result.status == 0, result.stderr.isEmpty,
                       let parsed = parseStatus(result.stdout) {
                        hasTrackedChanges = parsed.tracked
                        hasLocalOnlyFiles = parsed.localOnly
                    } else {
                        addReason("无法核验 Git 状态")
                    }
                case .failed:
                    addReason("无法核验 Git 状态")
                case .cancelled:
                    stop = .cancelled
                case .deadline:
                    stop = .deadline
                }

                if stop == nil {
                    let refsOutcome = await runGit(
                        git,
                        baseArguments + [
                            "for-each-ref", "--count=1", "--format=%(refname)", "refs/remotes"
                        ],
                        cap: metadataCap,
                        deadline: deadline,
                        runner: runner
                    )
                    switch refsOutcome {
                    case .result(let result):
                        if result.status == 0, result.stderr.isEmpty,
                           let hasRemote = parseRemoteRefs(result.stdout) {
                            if hasRemote {
                                let countOutcome = await runGit(
                                    git,
                                    baseArguments + [
                                        "rev-list", "--count", "--no-merges", "HEAD", "--not", "--remotes"
                                    ],
                                    cap: metadataCap,
                                    deadline: deadline,
                                    runner: runner
                                )
                                switch countOutcome {
                                case .result(let countResult):
                                    if countResult.status == 0, countResult.stderr.isEmpty,
                                       let count = parseNonNegativeInt(countResult.stdout) {
                                        uniqueCommitCount = count
                                    } else {
                                        addReason("无法核验独有提交")
                                    }
                                case .failed:
                                    addReason("无法核验独有提交")
                                case .cancelled:
                                    stop = .cancelled
                                case .deadline:
                                    stop = .deadline
                                }
                            } else {
                                uniqueCommitCount = nil
                                addReason("未发现远端引用，无法判定独有提交")
                            }
                        } else {
                            addReason("无法核验远端引用")
                        }
                    case .failed:
                        addReason("无法核验远端引用")
                    case .cancelled:
                        stop = .cancelled
                    case .deadline:
                        stop = .deadline
                    }
                }

                if stop == nil {
                    let logOutcome = await runGit(
                        git,
                        baseArguments + ["log", "-1", "--format=%ct"],
                        cap: metadataCap,
                        deadline: deadline,
                        runner: runner
                    )
                    switch logOutcome {
                    case .result(let result):
                        if result.status == 0, result.stderr.isEmpty,
                           let date = parseTimestamp(result.stdout) {
                            lastActivity = date
                        } else {
                            addReason("无法核验最近提交时间")
                        }
                    case .failed:
                        addReason("无法核验最近提交时间")
                    case .cancelled:
                        stop = .cancelled
                    case .deadline:
                        stop = .deadline
                    }
                }
            } else {
                addReason("未找到可用的 git")
            }
        }

        let state: State
        if let stop {
            state = .unknown(stop == .cancelled ? "检查已取消" : "检查超时")
        } else if !reasons.isEmpty {
            state = .unknown(reasons.joined(separator: "；"))
        } else {
            state = .ready
        }

        let threshold = Double(idleDays) * 86_400
        let isIdleCandidate: Bool
        if state == .ready, let lastActivity {
            isIdleCandidate = now.timeIntervalSince(lastActivity) > threshold
        } else {
            isIdleCandidate = false
        }
        let isCompletedCandidate = state == .ready
            && hasTrackedChanges == false
            && hasLocalOnlyFiles == false
            && uniqueCommitCount == 0
            && !isLocked
            && !hasSubmoduleConfig

        var retentionNotes: [String] = []
        if hasTrackedChanges == true {
            retentionNotes.append("有已跟踪文件的未提交改动")
        }
        if hasLocalOnlyFiles == true {
            retentionNotes.append("有仅本地文件（未跟踪）")
        }
        if let uniqueCommitCount, uniqueCommitCount > 0 {
            retentionNotes.append("有 \(uniqueCommitCount) 个独有提交")
        }
        if isLocked {
            retentionNotes.append("工作树已锁定")
        }
        if hasSubmoduleConfig {
            retentionNotes.append("发现子模块配置，未展开校验")
        }
        if let lastActivity, now.timeIntervalSince(lastActivity) <= threshold {
            retentionNotes.append("近期有提交活动")
        }
        if case .unknown = state {
            retentionNotes.append("存在无法核验项，保留不判候选")
        }

        let worktree = Worktree(
            id: relativePath,
            container: container,
            name: name,
            path: relativePath,
            isLinkedWorktree: isLinkedWorktree,
            isLocked: isLocked,
            hasSubmoduleConfig: hasSubmoduleConfig,
            hasTrackedChanges: hasTrackedChanges,
            hasLocalOnlyFiles: hasLocalOnlyFiles,
            uniqueCommitCount: uniqueCommitCount,
            lastActivity: lastActivity,
            state: state,
            retentionNotes: retentionNotes,
            isIdleCandidate: isIdleCandidate,
            isCompletedCandidate: isCompletedCandidate
        )
        return AuditOutcome(worktree: worktree, stop: stop)
    }

    // MARK: - Git command runner

    private enum GitOutcome {
        case result(BoundedReadCommand.Result)
        case failed
        case cancelled
        case deadline
    }

    private static func runGit(
        _ executable: URL,
        _ arguments: [String],
        cap: UInt64,
        deadline: TimeInterval,
        runner: @escaping CommandRunner
    ) async -> GitOutcome {
        if Task.isCancelled { return .cancelled }
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else { return .deadline }
        let timeout = min(perCommandTimeout, remaining)
        do {
            let result = try await runner(executable, arguments, timeout, cap, gitEnvironment)
            if Task.isCancelled { return .cancelled }
            return .result(result)
        } catch is CancellationError {
            return .cancelled
        } catch {
            return .failed
        }
    }

    private static func resolveGitBinary(deadline: TimeInterval) async -> URL? {
        func realGit(_ path: String) -> URL? {
            let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            // 不使用 Apple 的 /usr/bin/git shim（可能触发安装开发者工具提示）。
            guard url.path != "/usr/bin/git" else { return nil }
            var info = stat()
            guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
                  FileManager.default.isExecutableFile(atPath: url.path) else {
                return nil
            }
            return url
        }
        for path in ["/opt/homebrew/bin/git", "/usr/local/bin/git"] {
            if let git = realGit(path) { return git }
        }
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else { return nil }
        let result: BoundedReadCommand.Result
        do {
            result = try await BoundedReadCommand.run(
                URL(fileURLWithPath: "/usr/bin/xcode-select"),
                arguments: ["-p"],
                timeout: min(0.8, remaining),
                scanDeadline: deadline,
                cap: 32 * 1024
            )
        } catch {
            return nil
        }
        guard result.status == 0, result.stderr.isEmpty,
              let text = String(data: result.stdout, encoding: .utf8),
              text.hasPrefix("/"), text.last == "\n" else {
            return nil
        }
        let developerDirectory = String(text.dropLast())
        guard !developerDirectory.isEmpty,
              !developerDirectory.contains("\n"),
              !developerDirectory.utf8.contains(0) else {
            return nil
        }
        return realGit(developerDirectory + "/usr/bin/git")
    }

    // MARK: - .git file lock inspection

    private enum LockInspection {
        case resolved(Bool)
        case unknown(String)
    }

    private static func inspectLock(
        worktreeFD: Int32,
        worktreePath: String,
        rootFD: Int32,
        rootPath: String,
        gitInfo: stat
    ) -> LockInspection {
        guard gitInfo.st_size >= 0, gitInfo.st_size <= Int64(maxGitFileBytes) else {
            return .unknown("无法解析工作树 gitdir")
        }
        let fd = ".git".withCString {
            openat(worktreeFD, $0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard fd >= 0 else { return .unknown("无法解析工作树 gitdir") }
        defer { close(fd) }
        var opened = stat()
        guard fstat(fd, &opened) == 0,
              (opened.st_mode & S_IFMT) == S_IFREG,
              opened.st_dev == gitInfo.st_dev,
              opened.st_ino == gitInfo.st_ino,
              opened.st_size >= 0,
              opened.st_size <= Int64(maxGitFileBytes) else {
            return .unknown("无法解析工作树 gitdir")
        }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        let chunkSize = buffer.count
        while data.count <= maxGitFileBytes {
            let count = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(fd, base, chunkSize)
            }
            if count < 0 {
                if errno == EINTR { continue }
                return .unknown("无法解析工作树 gitdir")
            }
            if count == 0 { break }
            data.append(buffer, count: count)
            if data.count > maxGitFileBytes { return .unknown("无法解析工作树 gitdir") }
        }
        guard let text = String(data: data, encoding: .utf8) else {
            return .unknown("无法解析工作树 gitdir")
        }

        let rawFirstLine: Substring
        if let newline = text.firstIndex(of: "\n") {
            rawFirstLine = text[..<newline]
        } else {
            rawFirstLine = text[...]
        }
        var line = String(rawFirstLine)
        if line.hasSuffix("\r") { line.removeLast() }
        let prefix = "gitdir: "
        guard line.hasPrefix(prefix) else { return .unknown("无法解析工作树 gitdir") }
        let rawPath = String(line.dropFirst(prefix.count))
        guard !rawPath.isEmpty,
              !rawPath.utf8.contains(0),
              !rawPath.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            return .unknown("无法解析工作树 gitdir")
        }

        let normalized: String?
        if rawPath.hasPrefix("/") {
            normalized = normalizeAbsolutePath(rawPath)
        } else {
            normalized = resolveRelativePath(baseDirectory: worktreePath, relative: rawPath)
        }
        guard let gitdirPath = normalized else {
            return .unknown("无法解析工作树 gitdir")
        }
        guard gitdirPath != rootPath, isPath(gitdirPath, containedIn: rootPath) else {
            return .unknown("gitdir 超出扫描范围")
        }
        let components = relativeComponents(of: gitdirPath, under: rootPath)
        guard !components.isEmpty else { return .unknown("gitdir 超出扫描范围") }

        let openResult = openRelativeDirectory(rootFD: rootFD, components: components)
        let gitdirFD: Int32
        switch openResult {
        case .opened(let fd):
            gitdirFD = fd
        case .missing:
            return .unknown("无法核验锁定状态")
        case .invalid:
            return .unknown("无法核验锁定状态")
        }
        defer { close(gitdirFD) }

        var lockInfo = stat()
        let rc = "locked".withCString {
            fstatat(gitdirFD, $0, &lockInfo, AT_SYMLINK_NOFOLLOW)
        }
        if rc == 0 {
            return (lockInfo.st_mode & S_IFMT) == S_IFREG
                ? .resolved(true)
                : .unknown("锁定标记不是普通文件")
        }
        let code = errno
        if code == ENOENT || code == ENOTDIR { return .resolved(false) }
        return .unknown("无法核验锁定状态")
    }

    // MARK: - Safe path helpers

    private enum OpenDirectoryResult {
        case missing
        case invalid(String)
        case opened(Int32)
    }

    private static func openRelativeDirectory(
        rootFD: Int32,
        components: [String]
    ) -> OpenDirectoryResult {
        guard !components.isEmpty else { return .invalid("容器路径为空") }
        var current = rootFD
        var owned: Int32 = -1
        defer { if owned >= 0 { close(owned) } }
        for (index, component) in components.enumerated() {
            var info = stat()
            let rc = component.withCString { fstatat(current, $0, &info, AT_SYMLINK_NOFOLLOW) }
            guard rc == 0 else {
                let code = errno
                if code == ENOENT || code == ENOTDIR { return .missing }
                return .invalid("无法读取目录")
            }
            let type = info.st_mode & S_IFMT
            guard type == S_IFDIR else {
                return .invalid(type == S_IFLNK ? "符号链接，未跟随" : "不是真实目录，未跟随")
            }
            let next = component.withCString {
                openat(current, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            }
            guard next >= 0 else {
                let code = errno
                if code == ENOENT { return .missing }
                if code == ELOOP || code == ENOTDIR { return .invalid("不是真实目录，未跟随") }
                return .invalid("无法打开目录")
            }
            var opened = stat()
            guard fstat(next, &opened) == 0,
                  (opened.st_mode & S_IFMT) == S_IFDIR,
                  opened.st_dev == info.st_dev,
                  opened.st_ino == info.st_ino else {
                close(next)
                return .invalid("目录已变化，未跟随")
            }
            if owned >= 0 { close(owned) }
            owned = next
            current = next
            if index == components.count - 1 {
                let result = owned
                owned = -1
                return .opened(result)
            }
        }
        return .invalid("容器路径为空")
    }

    private static func lexicalAbsolutePath(_ path: String) -> String? {
        normalizeAbsolutePath(path)
    }

    private static func normalizeAbsolutePath(_ path: String) -> String? {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        var stack: [String] = []
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            if component == "." { continue }
            if component == ".." {
                guard !stack.isEmpty else { return nil }
                stack.removeLast()
                continue
            }
            stack.append(String(component))
        }
        guard !stack.isEmpty else { return "/" }
        return "/" + stack.joined(separator: "/")
    }

    private static func resolveRelativePath(baseDirectory: String, relative: String) -> String? {
        guard let base = normalizeAbsolutePath(baseDirectory), !relative.isEmpty else {
            return nil
        }
        var stack = base.split(separator: "/").map(String.init)
        for component in relative.split(separator: "/", omittingEmptySubsequences: true) {
            let part = String(component)
            if part == "." { continue }
            if part == ".." {
                guard !stack.isEmpty else { return nil }
                stack.removeLast()
                continue
            }
            stack.append(part)
        }
        guard !stack.isEmpty else { return "/" }
        return "/" + stack.joined(separator: "/")
    }

    private static func isPath(_ path: String, containedIn root: String) -> Bool {
        if root == "/" { return path.hasPrefix("/") }
        return path == root || path.hasPrefix(root + "/")
    }

    private static func relativeComponents(of path: String, under root: String) -> [String] {
        if path == root { return [] }
        let prefix = root == "/" ? "/" : root + "/"
        guard path.hasPrefix(prefix) else { return [] }
        return path.dropFirst(prefix.count).split(separator: "/").map(String.init)
    }

    private static func joinAbsolute(rootPath: String, relative: String) -> String {
        if rootPath == "/" { return "/" + relative }
        return rootPath + "/" + relative
    }

    // MARK: - Output parsing

    private static func parseStatus(_ data: Data) -> (tracked: Bool, localOnly: Bool)? {
        guard !data.isEmpty else { return (false, false) }
        guard data.last == 0 else { return nil }
        let bytes = [UInt8](data)
        var index = 0
        var tracked = false
        var localOnly = false
        var expectingRenameSource = false

        while index < bytes.count {
            if expectingRenameSource {
                guard let end = bytes[index...].firstIndex(of: 0), end > index else { return nil }
                index = end + 1
                expectingRenameSource = false
                continue
            }
            guard let end = bytes[index...].firstIndex(of: 0) else { return nil }
            let record = bytes[index..<end]
            guard record.count >= 4, record[record.startIndex + 2] == 0x20 else { return nil }
            let x = record[record.startIndex]
            let y = record[record.startIndex + 1]
            guard isAllowedStatusByte(x), isAllowedStatusByte(y), !(x == 0x20 && y == 0x20) else {
                return nil
            }
            if x == 0x3F && y == 0x3F {
                localOnly = true
            } else {
                tracked = true
            }
            if x == 0x52 || x == 0x43 || y == 0x52 || y == 0x43 {
                expectingRenameSource = true
            }
            index = end + 1
        }
        guard !expectingRenameSource else { return nil }
        return (tracked, localOnly)
    }

    private static func isAllowedStatusByte(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x20, // space
             0x4D, // M
             0x54, // T
             0x41, // A
             0x44, // D
             0x52, // R
             0x43, // C
             0x55, // U
             0x3F, // ?
             0x21: // !
            return true
        default:
            return false
        }
    }

    private static func parseRemoteRefs(_ data: Data) -> Bool? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        guard !text.utf8.contains(0) else { return nil }
        let lines = text
            .split(whereSeparator: { $0 == "\n" || $0 == "\r" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard let first = lines.first else { return false }
        guard first.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F }),
              !first.contains(where: { $0.isWhitespace }) else {
            return nil
        }
        return true
    }

    private static func parseNonNegativeInt(_ data: Data) -> Int? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf8.allSatisfy({ (48...57).contains($0) }) else {
            return nil
        }
        return Int(trimmed)
    }

    private static func parseTimestamp(_ data: Data) -> Date? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf8.allSatisfy({ (48...57).contains($0) }),
              let seconds = Int64(trimmed),
              seconds >= 0 else {
            return nil
        }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    private static func entryName(_ entry: UnsafeMutablePointer<dirent>) -> String {
        withUnsafePointer(to: &entry.pointee.d_name) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
                String(cString: $0)
            }
        }
    }
}
