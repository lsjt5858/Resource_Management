import Darwin
import Foundation

extension OptimizeLocalPass {
    public enum Mode: Sendable { case inspect, maintain }

    @concurrent public static func perform(_ step: OptimizeStep, mode: Mode) async throws -> Observation {
        let observation = try await inspect(step)
        try Task.checkCancellation()
        guard mode == .maintain, observation.state == .ready else { return observation }
        let env = ProcessInfo.processInfo.environment
        guard getuid() != 0, env["MOLE_TEST_NO_AUTH"] != "1", env["MOLE_TEST_MODE"] != "1", env["MOLE_DRY_RUN"] != "1" else {
            return Observation(.skipped, "当前运行模式仅检查")
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let exclusions = try? excludedSteps(home: home) else { return Observation(.unavailable, "无法核实优化白名单，已保留") }
        guard !exclusions.contains(step.exclusion) else { return Observation(.skipped, "在优化白名单中") }
        guard let command = refreshCommand(step, uid: getuid()) else { return observation }
        try Task.checkCancellation()
        let result = try await BoundedReadCommand.run(URL(fileURLWithPath: command.0), arguments: command.1, timeout: 5, cap: 131072)
        let ok = result.status == 0
        var reason = ok ? (step.repair ? "已刷新" : "已完成") : "系统命令未成功（\(result.status)）"
        if env["MO_NO_OPLOG"] != "1", !appendOperation(home: home, step: step, ok: ok) { reason += " · 无法写入操作日志" }
        return Observation(ok ? .done : .failed, reason)
    }

    static func refreshCommand(_ step: OptimizeStep, uid: uid_t) -> (String, [String])? {
        if let label = step.service {
            return ("/bin/launchctl", ["kickstart", "-k", "gui/\(uid)/\(label)"])
        }
        switch step {
        case .quickLook: return ("/usr/bin/qlmanage", ["-r"])
        case .thumbnails: return ("/usr/bin/qlmanage", ["-r", "cache"])
        default: return nil
        }
    }

    static func excludedSteps(home: URL) throws -> Set<String> {
        for name in ["whitelist_optimize", "whitelist_checks"] {
            let path = home.appendingPathComponent(".config/mole/" + name).path
            let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            if fd < 0 && errno == ENOENT { continue }
            guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? file.close() }
            var st = stat()
            guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadCorruptFile) }
            let data = try file.read(upToCount: 65537) ?? Data()
            guard data.count <= 65536,
                  let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
            return Set(text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") })
        }
        return []
    }

    private static func appendOperation(home: URL, step: OptimizeStep, ok: Bool) -> Bool {
        let dir = home.appendingPathComponent("Library/Logs/mole", isDirectory: true)
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) } catch { return false }
        let fd = open(dir.appendingPathComponent("operations.log").path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return false }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX"); fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let line = "[\(fmt.string(from: Date()))] [optimize] \(ok ? "REBUILT" : "FAILED") \(step.rawValue) (desktop refresh)\n"
        return Data(line.utf8).withUnsafeBytes { write(fd, $0.baseAddress, $0.count) == $0.count }
    }
}
