import Darwin
import Foundation

enum BoundedReadCommand {
    /// Some tools write a structured report to a file and show progress only on a terminal.
    struct TerminalReport: Sendable {
        let fileArgument: @Sendable (URL) -> String
        let receive: @Sendable (Data) async -> Void
    }

    struct Result {
        let status: Int32
        let stdout: Data
        let stderr: Data
    }

    @concurrent static func run(
        _ file: URL, arguments: [String], timeout: TimeInterval,
        scanDeadline: TimeInterval = .infinity, cap: UInt64 = 32 * 1024 * 1024,
        environment: [String] = [], terminalReport: TerminalReport? = nil
    ) async throws -> Result {
        try Task.checkCancellation()
        let fm = FileManager.default
        let clock = ProcessInfo.processInfo
        let deadline = min(scanDeadline, clock.systemUptime + timeout)
        guard deadline > clock.systemUptime else { throw CLIError.timeout }

        let scratch = fm.temporaryDirectory.appendingPathComponent("resource-management-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }
        let home = scratch.appendingPathComponent("home", isDirectory: true)
        let childTemp = scratch.appendingPathComponent("tmp", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: false)
        // A tool may use generic names such as stdout or stderr for its own scratch files.
        try fm.createDirectory(at: childTemp, withIntermediateDirectories: false)
        let out = scratch.appendingPathComponent("stdout")
        let err = scratch.appendingPathComponent("stderr")
        try Data().write(to: out); try Data().write(to: err)
        let stdout = try FileHandle(forWritingTo: out); defer { try? stdout.close() }
        let stderr = try FileHandle(forWritingTo: err); defer { try? stderr.close() }
        let terminal = try terminalReport.map { _ in try ProgressTerminal() }
        let commandArguments = arguments + (terminalReport.map { [$0.fileArgument(out)] } ?? [])

        // Isolate scan workers so cancellation or timeout stops their process group.
        var actions: posix_spawn_file_actions_t?; var attrs: posix_spawnattr_t?
        let rcA = posix_spawn_file_actions_init(&actions)
        guard rcA == 0 else { throw CLIError.failed(rcA) }
        defer { posix_spawn_file_actions_destroy(&actions) }
        let rcB = posix_spawnattr_init(&attrs)
        guard rcB == 0 else { throw CLIError.failed(rcB) }
        defer { posix_spawnattr_destroy(&attrs) }
        for rc in [posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0),
                   posix_spawn_file_actions_adddup2(&actions, terminal?.writer.fileDescriptor ?? stdout.fileDescriptor, STDOUT_FILENO),
                   posix_spawn_file_actions_adddup2(&actions, terminal?.writer.fileDescriptor ?? stderr.fileDescriptor, STDERR_FILENO),
                   // Handles open in the app must not stay open in an unrelated read worker.
                   posix_spawnattr_setflags(&attrs, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)),
                   posix_spawnattr_setpgroup(&attrs, 0)] where rc != 0 { throw CLIError.failed(rc) }
        let base = ["HOME=\(home.path)", "TMPDIR=\(childTemp.path)/", "LC_ALL=C", "TERM=dumb",
                    "PATH=/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"]
        var argv = ([file.path] + commandArguments).map { strdup($0) } + [nil]
        defer { for p in argv { free(p) } }
        // Foundation-backed system tools may otherwise use the login user's HTTP cache.
        let reportEnvironment = terminalReport == nil ? [] : ["CFFIXED_USER_HOME=\(home.path)"]
        var envp = (base + reportEnvironment + environment).map { strdup($0) } + [nil]
        defer { for p in envp { free(p) } }
        try Task.checkCancellation()
        guard deadline > clock.systemUptime else { throw CLIError.timeout }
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
        func checkOutputSize() throws {
            for descriptor in [stdout.fileDescriptor, stderr.fileDescriptor] {
                var info = stat()
                guard fstat(descriptor, &info) == 0 else { throw CLIError.failed(errno) }
                if info.st_size > cap { throw CLIError.tooLarge }
            }
        }
        var nextSample: TimeInterval = 0
        var terminalBytes: UInt64 = 0
        while true {
            try Task.checkCancellation()
            var event = siginfo_t()
            let result = waitid(P_PID, id_t(pid), &event, WEXITED | WNOHANG | WNOWAIT)
            if result < 0 {
                let error = errno
                if error == ECHILD { reaped = true }
                if error != EINTR { throw CLIError.failed(error) }
            } else if event.si_pid == pid {
                // A successful leader can still leave workers in its group.
                // Keep its PID reserved until the last group signal is sent.
                _ = kill(-pid, SIGKILL)
                var waited: pid_t
                repeat { waited = waitpid(pid, &status, 0) } while waited == -1 && errno == EINTR
                if waited != pid {
                    let error = errno
                    if error == ECHILD { reaped = true }
                    throw CLIError.failed(error)
                }
                reaped = true
                break
            }
            try checkOutputSize()
            if let terminal, let terminalReport, clock.systemUptime >= nextSample {
                nextSample = clock.systemUptime + 0.5
                if let bytes = try terminal.readChunk() {
                    terminalBytes += UInt64(bytes.count)
                    guard terminalBytes <= cap else { throw CLIError.tooLarge }
                    await terminalReport.receive(bytes)
                }
            }
            let remaining = deadline - clock.systemUptime
            guard remaining > 0 else { throw CLIError.timeout }
            try await Task.sleep(for: .seconds(min(0.05, remaining)))
        }
        try Task.checkCancellation()
        try checkOutputSize()
        let sig = status & 0x7f
        let exit = sig == 0 ? (status >> 8) & 0xff : 128 + sig
        if terminal != nil {
            // The reporting tool can atomically replace the file: read the final inode with a cap.
            let file = try FileHandle(forReadingFrom: out)
            defer { try? file.close() }
            let data = try file.read(upToCount: Int(min(cap, UInt64(Int.max - 1))) + 1) ?? Data()
            guard UInt64(data.count) <= cap else { throw CLIError.tooLarge }
            return Result(status: exit, stdout: data, stderr: Data())
        }
        return Result(status: exit, stdout: try Data(contentsOf: out), stderr: try Data(contentsOf: err))
    }
}

private struct ProgressTerminal {
    let reader, writer: FileHandle

    init() throws {
        var master: Int32 = -1, slave: Int32 = -1
        guard openpty(&master, &slave, nil, nil, nil) == 0 else { throw CLIError.failed(errno) }
        reader = FileHandle(fileDescriptor: master, closeOnDealloc: true)
        writer = FileHandle(fileDescriptor: slave, closeOnDealloc: true)
        guard fcntl(master, F_SETFD, FD_CLOEXEC) != -1, fcntl(slave, F_SETFD, FD_CLOEXEC) != -1,
              fcntl(master, F_SETFL, O_NONBLOCK) != -1 else { throw CLIError.failed(errno) }
    }

    func readChunk() throws -> Data? {
        var bytes = [UInt8](repeating: 0, count: 16_384)
        let n = Darwin.read(reader.fileDescriptor, &bytes, bytes.count)
        if n > 0 { return Data(bytes.prefix(n)) }
        if n == 0 || errno == EAGAIN || errno == EINTR { return nil }
        throw CLIError.failed(errno)
    }
}
