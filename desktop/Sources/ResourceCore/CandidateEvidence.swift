import Darwin
import Foundation

public struct CandidateEvidence: Sendable {
    public enum Gap: String, Sendable {
        case incompleteMeasurement = "候选范围未完整测量"
        case changed = "扫描期间目录已变化"
        case timeout = "检查超时"
        case outputLimit = "检查结果超出上限"
        case unavailable = "工具、权限或返回结果不可用"

        init(_ error: Error) {
            switch error {
            case CLIError.timeout: self = .timeout
            case CLIError.tooLarge: self = .outputLimit
            default: self = .unavailable
            }
        }
    }

    public enum OpenHandles: Sendable, Equatable {
        case found, notObserved, unknown(Gap)

        public var description: String {
            switch self {
            case .found: "本次在当前用户进程中发现打开项"
            case .notObserved: "本次在可见的当前用户进程中未发现打开项"
            case .unknown(let gap): "无法核实进程占用：\(gap.rawValue)"
            }
        }
    }

    public enum GitTracking: Sendable, Equatable {
        case tracked, notTracked, notInWorktree, unknown(Gap)

        public var description: String {
            switch self {
            case .tracked: "Git 已跟踪此路径或其中的内容"
            case .notTracked: "未在 Git 索引中发现跟踪项"
            case .notInWorktree: "未发现包含此项目的 Git 工作树"
            case .unknown(let gap): "无法核实 Git 跟踪：\(gap.rawValue)"
            }
        }
    }

    public let openHandles: OpenHandles
    public let gitTracking: GitTracking

    var requiresRetention: Bool {
        openHandles != .notObserved || (gitTracking != .notTracked && gitTracking != .notInWorktree)
    }

    var retentionReasons: [String] {
        var reasons: [String] = []
        if openHandles != .notObserved { reasons.append(openHandles.description) }
        if gitTracking != .notTracked && gitTracking != .notInWorktree { reasons.append(gitTracking.description) }
        return reasons
    }

    static func unknown(_ gap: Gap) -> Self {
        Self(openHandles: .unknown(gap), gitTracking: .unknown(gap))
    }
}

struct CandidateDirectoryIdentity: Equatable {
    let device: dev_t
    let inode: ino_t

    init?(_ url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        device = info.st_dev
        inode = info.st_ino
    }
}

enum CandidateEvidenceProbe {
    static func openHandles(at directory: URL, deadline: TimeInterval) async throws -> CandidateEvidence.OpenHandles {
        let result: BoundedReadCommand.Result
        do {
            result = try await BoundedReadCommand.run(
                URL(fileURLWithPath: "/usr/sbin/lsof"),
                arguments: ["-nP", "-a", "-u", String(getuid()), "-Fpf", "+D", directory.path],
                timeout: 1.5, scanDeadline: deadline, cap: 256 * 1024
            )
        } catch is CancellationError { throw CancellationError() }
        catch { return .unknown(.init(error)) }

        guard result.stderr.isEmpty, result.status == 0 || result.status == 1 else { return .unknown(.unavailable) }
        if result.status == 1 && result.stdout.isEmpty { return .notObserved }
        // With +D, macOS lsof can return 1 even when it emits a matching file record.
        // Read only process/file record identifiers; no process or private file names leave lsof.
        guard let text = String(data: result.stdout, encoding: .utf8), text.last == "\n" else { return .unknown(.unavailable) }
        var hasProcess = false
        var hasFile = false
        for line in text.dropLast().split(separator: "\n", omittingEmptySubsequences: false) {
            let value = line.dropFirst()
            guard !value.isEmpty else { return .unknown(.unavailable) }
            switch line.first {
            case "p" where value.utf8.allSatisfy({ (48...57).contains($0) }): hasProcess = true
            case "f" where hasProcess: hasFile = true
            default: return .unknown(.unavailable)
            }
        }
        return hasFile ? .found : .unknown(.unavailable)
    }

    static func gitTracking(
        at root: URL, candidates: [URL], deadline: TimeInterval
    ) async throws -> [String: CandidateEvidence.GitTracking] {
        guard !candidates.isEmpty else { return [:] }
        var folder = root
        var git: URL?
        var foundWorktree = false
        var gap: CandidateEvidence.Gap?
        var tracked = Set<String>()
        while true {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { gap = .timeout; break }
            let marker = folder.appendingPathComponent(".git")
            var metadata = stat()
            if lstat(marker.path, &metadata) == 0 {
                foundWorktree = true
                let type = metadata.st_mode & S_IFMT
                if type == S_IFDIR || type == S_IFREG {
                    do {
                        if git == nil { git = try await gitBinary(deadline: deadline) }
                        if let git {
                            let paths = try await trackedPaths(at: folder, marker: marker, git: git, deadline: deadline)
                            let parentDepth = folder.pathComponents.count
                            let relative = candidates.map {
                                ($0.path, folded($0.pathComponents.dropFirst(parentDepth).joined(separator: "/")))
                            }
                            for (offset, path) in paths.enumerated() {
                                if offset.isMultiple(of: 256) {
                                    try Task.checkCancellation()
                                    guard ProcessInfo.processInfo.systemUptime < deadline else { throw CLIError.timeout }
                                }
                                let path = folded(String(path))
                                // Slash followed by a combining mark can form one Swift Character.
                                for (id, name) in relative where path == name || path.utf8.starts(with: (name + "/").utf8) {
                                    tracked.insert(id)
                                }
                            }
                        } else { gap = .unavailable }
                    } catch is CancellationError { throw CancellationError() }
                    catch { gap = .init(error) }
                } else { gap = .unavailable }
            } else if errno != ENOENT { gap = .unavailable }

            if folder.path == "/" || tracked.count == candidates.count { break }
            let parent = folder.deletingLastPathComponent()
            if parent.path.isEmpty || parent.path == folder.path { break }
            folder = parent
        }
        return Dictionary(uniqueKeysWithValues: candidates.map {
            ($0.path, tracked.contains($0.path) ? .tracked :
                gap.map(CandidateEvidence.GitTracking.unknown) ?? (foundWorktree ? .notTracked : .notInWorktree))
        })
    }

    private static func folded(_ path: String) -> String {
        // A case or Unicode spelling difference on macOS must not hide a tracked path.
        path.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX")).precomposedStringWithCanonicalMapping
    }

    private static func trackedPaths(
        at root: URL, marker: URL, git: URL, deadline: TimeInterval
    ) async throws -> [Substring] {
        // Only read the index. Ignore inherited Git routing and disable repository fsmonitor hooks.
        let result = try await BoundedReadCommand.run(
            git,
            arguments: ["-c", "core.fsmonitor=false", "--git-dir=\(marker.path)", "--work-tree=\(root.path)",
                        "-C", root.path, "ls-files", "--cached", "--full-name", "-z"],
            timeout: 1.5, scanDeadline: deadline, cap: 4 * 1024 * 1024,
            environment: ["GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=/dev/null", "GIT_OPTIONAL_LOCKS=0",
                          "GIT_TERMINAL_PROMPT=0", "GIT_NO_LAZY_FETCH=1"]
        )
        guard result.status == 0, result.stderr.isEmpty else { throw CLIError.failed(result.status) }
        if result.stdout.isEmpty { return [] }
        guard let listing = String(data: result.stdout, encoding: .utf8), listing.last == "\0" else {
            throw CLIError.invalidJSON
        }
        let paths = listing.dropLast().split(separator: "\0", omittingEmptySubsequences: false)
        guard !paths.contains(where: \.isEmpty) else { throw CLIError.invalidJSON }
        return paths
    }

    private static func gitBinary(deadline: TimeInterval) async throws -> URL? {
        func realGit(_ path: String) -> URL? {
            let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            // Never run Apple's shim: it may prompt to install developer tools.
            guard url.path != "/usr/bin/git", FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
            return url
        }
        for path in ["/opt/homebrew/bin/git", "/usr/local/bin/git"] {
            if let git = realGit(path) { return git }
        }
        let result = try await BoundedReadCommand.run(
            URL(fileURLWithPath: "/usr/bin/xcode-select"), arguments: ["-p"],
            timeout: 0.8, scanDeadline: deadline, cap: 32 * 1024
        )
        guard result.status == 0, result.stderr.isEmpty,
              let text = String(data: result.stdout, encoding: .utf8), text.hasPrefix("/"), text.last == "\n" else { return nil }
        return realGit(String(text.dropLast()) + "/usr/bin/git")
    }
}
