import Darwin
import Foundation

/// F016 · 运行中数据保护（只读切片）。
///
/// 只检查固定 AI 数据目录当前是否被当前用户可见进程打开：
/// - 不识别或展示具体进程名，不退出进程，不删除、不修改任何数据，也不读取文件内容；
/// - 逐级用 `fstatat(AT_SYMLINK_NOFOLLOW)` / `openat(O_NOFOLLOW)` 确认目标是真实目录，
///   符号链接、普通文件或符号链接父目录都不跟随；
/// - 生产探测复用 `CandidateEvidenceProbe.openHandles(at:deadline:)` 的只读 lsof；
/// - 整体受 `deadlineSeconds` 预算约束，每个存在于真实目录的目标只获得
///   `min(1.5, 剩余预算)` 的绝对截止时间切片；
/// - 取消或预算耗尽时，当前及剩余目标保留为 `unknown` 并写入 `incomplete`。
public enum AIDataOccupancyAudit {
    public enum Status: Equatable, Sendable {
        /// 本次在当前用户可见进程中发现打开项；附带的简短说明不包含进程名。
        case inUse(String?)
        /// 已检查但未观察到打开项；不等于可安全清理。
        case notObserved
        /// 超时、权限、工具不可用、结果异常或预算/取消失败，原因为可读说明。
        case unknown(String)
        /// 固定数据目录不存在或不是真实目录（符号链接/普通文件/父目录不可用）。
        case pathMissing
    }

    public struct Target: Identifiable, Equatable, Sendable {
        /// 相对 home 的固定路径，稳定唯一。
        public let id: String
        public let tool: String
        /// 相对 home 的固定路径。
        public let path: String
        public let status: Status

        public init(id: String, tool: String, path: String, status: Status) {
            self.id = id
            self.tool = tool
            self.path = path
            self.status = status
        }
    }

    public struct Report: Equatable, Sendable {
        public let targets: [Target]
        public let incomplete: [String]
        public let checkedAt: Date

        public init(targets: [Target], incomplete: [String], checkedAt: Date) {
            self.targets = targets
            self.incomplete = incomplete
            self.checkedAt = checkedAt
        }
    }

    private struct Rule: Equatable, Sendable {
        let tool: String
        let path: String

        var components: [String] {
            path.split(separator: "/").map(String.init)
        }
    }

    /// 固定目标顺序即报告与界面的稳定顺序。
    private static let rules: [Rule] = [
        Rule(tool: "Claude Code", path: ".claude/projects"),
        Rule(tool: "Claude Code", path: ".claude/worktrees"),
        Rule(tool: "Codex", path: ".codex/sessions"),
        Rule(tool: "Codex", path: ".codex/worktrees"),
        Rule(tool: "Codex", path: ".codex/archived_sessions"),
        Rule(tool: "Cursor", path: "Library/Application Support/Cursor/User/workspaceStorage")
    ]

    private static let probeSliceSeconds: TimeInterval = 1.5
    private static let maxIncompleteNotes = 64

    /// 生产入口：检查当前用户 home 下的固定 AI 数据目录。
    public static func local(deadlineSeconds: Double = 6) async -> Report {
        let root = FileManager.default.homeDirectoryForCurrentUser
        return await scan(root: root, deadlineSeconds: deadlineSeconds, now: Date()) { directory, deadline in
            do {
                return try await CandidateEvidenceProbe.openHandles(at: directory, deadline: deadline)
            } catch is CancellationError {
                // scan 在 await 返回后检查 Task.isCancelled，会把当前及剩余目标记为已取消。
                return .unknown(.timeout)
            } catch {
                return .unknown(.unavailable)
            }
        }
    }

    /// 测试注入入口：所有固定目标都相对 `root` 解析，只调用注入的只读探针。
    static func scan(
        root: URL,
        deadlineSeconds: Double = 6,
        now: Date = Date(),
        probe: (URL, TimeInterval) async -> CandidateEvidence.OpenHandles
    ) async -> Report {
        func report(status: Status, incomplete: [String] = []) -> Report {
            makeReport(statuses: Array(repeating: status, count: rules.count), incomplete: incomplete, now: now)
        }

        guard root.isFileURL else {
            return report(
                status: .unknown("根目录路径无效"),
                incomplete: ["根目录路径无效，未检查固定数据目录"]
            )
        }
        if Task.isCancelled {
            return report(
                status: .unknown("检查已取消"),
                incomplete: ["检查已取消，部分目标未检查"]
            )
        }

        var rootInfo = stat()
        guard lstat(root.path, &rootInfo) == 0 else {
            let code = errno
            if code == ENOENT || code == ENOTDIR {
                return report(status: .pathMissing)
            }
            return report(
                status: .unknown("根目录无法读取"),
                incomplete: ["根目录无法读取，未检查固定数据目录"]
            )
        }
        guard rootInfo.st_mode & S_IFMT == S_IFDIR else {
            return report(
                status: .pathMissing,
                incomplete: ["根目录不是真实目录（符号链接或普通文件），未检查固定数据目录"]
            )
        }

        let rootFD = root.path.withCString {
            Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard rootFD >= 0 else {
            let code = errno
            if code == ENOENT { return report(status: .pathMissing) }
            if code == ELOOP || code == ENOTDIR {
                return report(
                    status: .pathMissing,
                    incomplete: ["根目录不是真实目录（符号链接或普通文件），未检查固定数据目录"]
                )
            }
            return report(
                status: .unknown("根目录无法读取"),
                incomplete: ["根目录无法读取，未检查固定数据目录"]
            )
        }
        defer { close(rootFD) }

        let overallDeadline = ProcessInfo.processInfo.systemUptime + max(0, deadlineSeconds)
        var statuses = [Status?](repeating: nil, count: rules.count)
        var incomplete: [String] = []

        func markRemaining(from index: Int, as status: Status) {
            guard index < statuses.count else { return }
            for position in index..<statuses.count {
                statuses[position] = status
            }
        }

        var index = 0
        while index < rules.count {
            let rule = rules[index]

            if Task.isCancelled {
                appendNote("检查已取消，部分目标未检查", to: &incomplete)
                markRemaining(from: index, as: .unknown("检查已取消"))
                break
            }
            let remainingBudget = overallDeadline - ProcessInfo.processInfo.systemUptime
            guard remainingBudget > 0 else {
                appendNote("检查时间预算已耗尽，部分目标未检查", to: &incomplete)
                markRemaining(from: index, as: .unknown("检查时间预算已耗尽"))
                break
            }

            switch inspectTarget(rule.components, rootFD: rootFD) {
            case .missing:
                statuses[index] = .pathMissing
                index += 1
                continue
            case .notRealDirectory:
                statuses[index] = .pathMissing
                appendNote("固定数据目录不是真实目录（符号链接或普通文件），未检查：\(rule.path)", to: &incomplete)
                index += 1
                continue
            case .unreadable:
                statuses[index] = .unknown("固定数据目录不可读取")
                appendNote("固定数据目录无法读取：\(rule.path)", to: &incomplete)
                index += 1
                continue
            case .realDirectory:
                break
            }

            if Task.isCancelled {
                appendNote("检查已取消，部分目标未检查", to: &incomplete)
                markRemaining(from: index, as: .unknown("检查已取消"))
                break
            }
            let remaining = overallDeadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else {
                appendNote("检查时间预算已耗尽，部分目标未检查", to: &incomplete)
                markRemaining(from: index, as: .unknown("检查时间预算已耗尽"))
                break
            }

            let probeDeadline = ProcessInfo.processInfo.systemUptime + min(probeSliceSeconds, remaining)
            let directory = rule.components.reduce(root) {
                $0.appendingPathComponent($1, isDirectory: true)
            }
            let result = await probe(directory, probeDeadline)

            if Task.isCancelled {
                appendNote("检查已取消，部分目标未检查", to: &incomplete)
                markRemaining(from: index, as: .unknown("检查已取消"))
                break
            }
            statuses[index] = map(result)
            index += 1
        }

        let resolved = statuses.map { $0 ?? .unknown("检查未完成") }
        return makeReport(statuses: resolved, incomplete: incomplete, now: now)
    }

    // MARK: - Mapping

    private static func makeReport(statuses: [Status], incomplete: [String], now: Date) -> Report {
        let targets = zip(rules, statuses).map { rule, status in
            Target(id: rule.path, tool: rule.tool, path: rule.path, status: status)
        }
        return Report(targets: targets, incomplete: incomplete, checkedAt: now)
    }

    private static func map(_ handles: CandidateEvidence.OpenHandles) -> Status {
        switch handles {
        case .found:
            return .inUse("本次在当前用户可见进程中检测到打开项")
        case .notObserved:
            return .notObserved
        case .unknown(let gap):
            return .unknown(gap.rawValue)
        }
    }

    private static func appendNote(_ note: String, to notes: inout [String]) {
        guard notes.count < maxIncompleteNotes, !notes.contains(note) else { return }
        notes.append(note)
    }

    // MARK: - No-follow real directory check

    private enum TargetPathState: Equatable {
        case realDirectory
        case missing
        case notRealDirectory
        case unreadable
    }

    /// 逐级检查固定相对路径：每一级都必须是真实目录；符号链接、普通文件或其他特殊文件
    /// 都返回 `.notRealDirectory`，不跟随也不打开链接目标。
    private static func inspectTarget(_ components: [String], rootFD: Int32) -> TargetPathState {
        var current = rootFD
        var owned: Int32 = -1
        defer { if owned >= 0 { close(owned) } }

        for component in components {
            var info = stat()
            let metadataStatus = component.withCString {
                fstatat(current, $0, &info, AT_SYMLINK_NOFOLLOW)
            }
            guard metadataStatus == 0 else {
                let code = errno
                if code == ENOENT { return .missing }
                if code == ENOTDIR { return .notRealDirectory }
                return .unreadable
            }
            guard info.st_mode & S_IFMT == S_IFDIR else {
                return .notRealDirectory
            }
            let next = component.withCString {
                openat(current, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            guard next >= 0 else {
                let code = errno
                if code == ENOENT { return .missing }
                if code == ELOOP || code == ENOTDIR { return .notRealDirectory }
                return .unreadable
            }
            if owned >= 0 { close(owned) }
            owned = next
            current = next
        }
        return .realDirectory
    }
}
