import Darwin
import Foundation

public struct Snapshot: Decodable, Sendable {
    public struct CPU: Decodable, Sendable { public let usage: Double?; public let logical_cpu: Int?; public let per_core: [Double]? }
    public struct Memory: Decodable, Sendable { public let total, used, available: UInt64?; public let used_percent: Double? }
    public struct Disk: Decodable, Sendable { public let mount, device: String; public let used, total: UInt64; public let used_percent: Double? }
    public let cpu: CPU?
    public let memory: Memory?
    public let disks: [Disk]?
    public let health_score: Double?
    public let collected_at: String?
}

public struct DiskReport: Decodable, Sendable {
    public struct Entry: Decodable, Sendable, Identifiable {
        public var id: String { path }
        public let name, path, scan_status: String
        public let size: Int64
        public let is_dir: Bool
    }
    // The Go CLI intentionally uses a smaller schema for this list.
    public struct LargeFile: Decodable, Sendable, Identifiable {
        public var id: String { path }
        public let name, path: String
        public let size: Int64
    }
    public let path, scan_status: String
    public let total_size: Int64
    // Go omits total_files for an empty scan.
    public let total_files: Int64?
    public let entries: [Entry]?
    public let large_files: [LargeFile]?

    public var rankedLargeFiles: [LargeFile] {
        (large_files ?? []).sorted { $0.size == $1.size ? $0.path < $1.path : $0.size > $1.size }
    }

    public func revealURL(for path: String) -> URL? {
        guard path.hasPrefix("/") else { return nil }
        let directory = URL(fileURLWithPath: self.path).resolvingSymlinksInPath().standardizedFileURL
        let target = URL(fileURLWithPath: path).standardizedFileURL
        let resolved = target.resolvingSymlinksInPath().standardizedFileURL
        let prefix = directory.path == "/" ? "/" : directory.path + "/"
        guard resolved.path.hasPrefix(prefix), resolved.path != directory.path,
              FileManager.default.fileExists(atPath: resolved.path) else { return nil }
        return resolved
    }
}

public struct InstalledApp: Decodable, Sendable, Identifiable {
    public var id: String { path }
    public let name, bundle_id, source, uninstall_name, path, size: String
}

public enum ReadRequest: Sendable {
    case status, directory(URL), applications

    var invocation: (file: String, arguments: [String], seconds: Double) {
        switch self {
        case .status: ("bin/status-go", ["--json"], 35)
        case .directory(let url): ("bin/analyze-go", ["--json", "--", url.path], 90)
        case .applications: ("mole", ["uninstall", "--list"], 120)
        }
    }
}

public enum CLIError: LocalizedError, Sendable {
    case noCheckout, missing(String), invalidDirectory, timeout, tooLarge, failed(Int32), invalidJSON
    public var errorDescription: String? {
        switch self {
        case .noCheckout: "找不到项目中的 CLI。请从当前项目构建并运行桌面端。"
        case .missing(let file): "缺少可执行文件：\(file)。请先在项目根目录构建 CLI。"
        case .invalidDirectory: "所选目录不存在、不可访问，或不是本地文件目录。"
        case .timeout: "读取超时。可缩小扫描范围或稍后重试。"
        case .tooLarge: "返回数据超过安全上限，请缩小扫描范围。"
        case .failed(let code): "读取失败（退出码 \(code)）。没有执行修改，请检查访问权限或 CLI 状态。"
        case .invalidJSON: "CLI 返回了无法识别的数据，请确认使用项目固定的 CLI 版本。"
        }
    }
}

public struct ReadOnlyCLI: Sendable {
    public let root: URL
    public init(root: URL) { self.root = root.standardizedFileURL }

    public static func locate() throws -> Self {
        let env = ProcessInfo.processInfo.environment
        var seeds = [URL(fileURLWithPath: FileManager.default.currentDirectoryPath)]
        if let executable = Bundle.main.executableURL { seeds.append(executable.resolvingSymlinksInPath().deletingLastPathComponent()) }
        if let root = env["RESOURCE_MANAGEMENT_ROOT"], root.hasPrefix("/") { seeds.insert(URL(fileURLWithPath: root), at: 0) }
        for seed in seeds {
            var folder = seed.standardizedFileURL
            for _ in 0..<12 {
                if FileManager.default.isExecutableFile(atPath: folder.appendingPathComponent("mole").path),
                   FileManager.default.fileExists(atPath: folder.appendingPathComponent("desktop/Package.swift").path) {
                    return Self(root: folder)
                }
                let parent = folder.deletingLastPathComponent()
                if parent.path == folder.path { break }
                folder = parent
            }
        }
        throw CLIError.noCheckout
    }

    public func status() async throws -> Snapshot { try await decode(.status) }
    public func analyze(_ url: URL) async throws -> DiskReport { try await decode(.directory(url)) }
    public func applications() async throws -> [InstalledApp] { try await decode(.applications) }

    private func decode<T: Decodable & Sendable>(_ request: ReadRequest) async throws -> T {
        let data = try await run(request)
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw CLIError.invalidJSON }
    }

    @concurrent private func run(_ request: ReadRequest) async throws -> Data {
        try Task.checkCancellation()
        if case .directory(let url) = request {
            var directory: ObjCBool = false
            guard url.isFileURL, FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue else { throw CLIError.invalidDirectory }
        }
        let cmd = request.invocation
        let file = root.appendingPathComponent(cmd.file)
        guard FileManager.default.isExecutableFile(atPath: file.path) else { throw CLIError.missing(cmd.file) }
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("resource-management-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }
        let home = scratch.appendingPathComponent("home", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: false)
        let out = scratch.appendingPathComponent("stdout")
        let err = scratch.appendingPathComponent("stderr")
        try Data().write(to: out); try Data().write(to: err)
        let stdout = try FileHandle(forWritingTo: out); defer { try? stdout.close() }
        let stderr = try FileHandle(forWritingTo: err); defer { try? stderr.close() }
        // Spawn an isolated process group: timeout/cancellation must include scan workers.
        var actions: posix_spawn_file_actions_t?; var attrs: posix_spawnattr_t?
        let rcA = posix_spawn_file_actions_init(&actions)
        guard rcA == 0 else { throw CLIError.failed(rcA) }
        defer { posix_spawn_file_actions_destroy(&actions) }
        let rcB = posix_spawnattr_init(&attrs)
        guard rcB == 0 else { throw CLIError.failed(rcB) }
        defer { posix_spawnattr_destroy(&attrs) }
        for rc in [posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0),
                   posix_spawn_file_actions_adddup2(&actions, stdout.fileDescriptor, STDOUT_FILENO),
                   posix_spawn_file_actions_adddup2(&actions, stderr.fileDescriptor, STDERR_FILENO),
                   posix_spawnattr_setflags(&attrs, Int16(POSIX_SPAWN_SETPGROUP)),
                   posix_spawnattr_setpgroup(&attrs, 0)] where rc != 0 { throw CLIError.failed(rc) }
        let arguments = [file.path] + cmd.arguments
        let environment = ["HOME=\(home.path)", "TMPDIR=\(scratch.path)/", "LC_ALL=C", "TERM=dumb",
                           "MO_NO_OPLOG=1", "MOLE_TEST_NO_AUTH=1", "HOMEBREW_NO_AUTO_UPDATE=1",
                           "PATH=/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"]
        var argv = arguments.map { strdup($0) } + [nil]; defer { for p in argv { free(p) } }
        var envp = environment.map { strdup($0) } + [nil]; defer { for p in envp { free(p) } }
        var pid: pid_t = 0
        let code = posix_spawn(&pid, file.path, &actions, &attrs, &argv, &envp)
        guard code == 0 else { throw CLIError.failed(code) }
        var reaped = false
        var status: Int32 = 0
        defer {
            if !reaped {
                _ = kill(-pid, SIGKILL)
                while waitpid(pid, &status, 0) == -1 && errno == EINTR { }
            }
        }
        let cap: UInt64 = 32 * 1024 * 1024
        func bytes(_ path: URL) throws -> UInt64 {
            (try fm.attributesOfItem(atPath: path.path)[.size] as? NSNumber)?.uint64Value ?? 0
        }
        let deadline = ProcessInfo.processInfo.systemUptime + cmd.seconds
        while true {
            try Task.checkCancellation()
            let result = waitpid(pid, &status, WNOHANG)
            if result == pid { reaped = true; break }
            if result < 0 && errno != EINTR { throw CLIError.failed(errno) }
            if try bytes(out) > cap || bytes(err) > cap { throw CLIError.tooLarge }
            if ProcessInfo.processInfo.systemUptime >= deadline { throw CLIError.timeout }
            try await Task.sleep(for: .milliseconds(100))
        }
        let sig = status & 0x7f
        let exit = sig == 0 ? (status >> 8) & 0xff : 128 + sig
        guard exit == 0 else { throw CLIError.failed(exit) }
        if try bytes(out) > cap || bytes(err) > cap { throw CLIError.tooLarge }
        return try Data(contentsOf: out)
    }
}
