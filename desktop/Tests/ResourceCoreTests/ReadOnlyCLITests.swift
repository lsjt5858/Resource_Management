import Darwin
import Foundation
import Testing
@testable import ResourceCore

private func checkout() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("resource-test-\(UUID())")
    try FileManager.default.createDirectory(at: root.appendingPathComponent("bin"), withIntermediateDirectories: true)
    return root
}

private func script(_ body: String, at url: URL) throws {
    try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
}

@Test func readArgumentsAreFixedAndPathIsNotShellSource() throws {
    let path = URL(fileURLWithPath: "/tmp/中文目录; $HOME")
    #expect(ReadRequest.status.invocation.arguments == ["--json"])
    #expect(ReadRequest.directory(path).invocation.arguments == ["--json", "--", path.path])
    #expect(ReadRequest.applications.invocation.arguments == ["uninstall", "--list"])
}

@Test func partialScanAndUnknownSizeRemainDistinctFromEmpty() throws {
    let data = Data(#"{"path":"/example","scan_status":"partial","total_size":0,"total_files":0,"entries":[{"name":"restricted","path":"/example/restricted","scan_status":"unavailable","size":0,"is_dir":true}]}"#.utf8)
    let decoded = try JSONDecoder().decode(DiskReport.self, from: data)
    #expect(decoded.scan_status == "partial")
    #expect(decoded.entries?.first?.scan_status == "unavailable")
    #expect(decoded.entries?.first?.size == 0)
}

@Test func missingValuesAreNotCoercedToZero() throws {
    let decoded = try JSONDecoder().decode(Snapshot.self, from: Data(#"{"memory":{"used_percent":0},"disks":[]}"#.utf8))
    #expect(decoded.cpu == nil)
    #expect(decoded.health_score == nil)
    #expect(decoded.memory?.used_percent == 0)
}

@Test func snapshotDoesNotUseAnExplanationForAnotherScoreOrMessage() throws {
    for (score, message) in [(90, "Good"), (84, "Stale")] {
        let json = #"{"health_score":84,"health_score_msg":"Good","health_explanation":{"score":\#(score),"message":"\#(message)","factors":[],"caps":[]}}"#
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
        #expect(snapshot.healthBreakdown.state == .unavailable)
        #expect(snapshot.healthBreakdown.score == 84)
        #expect(snapshot.healthBreakdown.message == "Good")
    }
}

@Test func childUsesPrivateHomeAndInvalidOutputSurfacesAnError() async throws {
    let root = try checkout(); defer { try? FileManager.default.removeItem(at: root) }
    let cli = ReadOnlyCLI(root: root)
    let target = root.appendingPathComponent("bin/status-go")
    try script("""
    test "$1" = --json && test "$#" = 1 || exit 90
    test "$MO_NO_OPLOG" = 1 || exit 91
    case "$HOME" in */resource-management-*/home) ;; *) exit 92 ;; esac
    printf '%s' '{"health_score":84}'
    """, at: target)
    #expect(try await cli.status().health_score == 84)
    try script("printf '%s' not-json", at: target)
    await #expect(throws: CLIError.self) { try await cli.status() }
}

@Test func cancellationStopsLongRunningProcess() async throws {
    let root = try checkout(); defer { try? FileManager.default.removeItem(at: root) }
    let start = root.appendingPathComponent("pid")
    try script("/bin/sleep 20 & child=$!\nprintf '%s %s' \"$$\" \"$child\" > \"${0%/bin/status-go}/pid\"\nwait", at: root.appendingPathComponent("bin/status-go"))
    let cli = ReadOnlyCLI(root: root)
    let task = Task { try await cli.status() }
    defer { task.cancel() }
    for _ in 0..<100 {
        if FileManager.default.fileExists(atPath: start.path) { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(FileManager.default.fileExists(atPath: start.path))
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
}

@Test func readCommandDoesNotInheritUnrelatedDescriptors() async throws {
    let fd = fcntl(STDIN_FILENO, F_DUPFD, 50)
    try #require(fd >= 50)
    defer { close(fd) }
    let result = try await BoundedReadCommand.run(
        URL(fileURLWithPath: "/bin/sh"),
        arguments: ["-c", #"test ! -e "/dev/fd/$1""#, "descriptor-fixture", String(fd)],
        timeout: 2
    )
    #expect(result.status == 0)
}

@Test func readCommandKeepsChildTemporaryFilesSeparateFromCapturedOutput() async throws {
    let result = try await BoundedReadCommand.run(
        URL(fileURLWithPath: "/bin/sh"),
        arguments: ["-c", """
        set -e
        printf 'temporary output' > "$TMPDIR/stdout"
        printf 'temporary diagnostics' > "$TMPDIR/stderr"
        printf 'report'
        printf 'notice' >&2
        """],
        timeout: 2
    )
    #expect(result.status == 0)
    #expect(result.stdout == Data("report".utf8))
    #expect(result.stderr == Data("notice".utf8))
}

@Test func readCommandStopsItsGroupWhenTheLeaderExits() async throws {
    let root = try checkout(); defer { try? FileManager.default.removeItem(at: root) }
    let ready = root.appendingPathComponent("worker-ready")
    let released = root.appendingPathComponent("release-worker")
    let escaped = root.appendingPathComponent("worker-escaped")
    let result = try await BoundedReadCommand.run(
        URL(fileURLWithPath: "/bin/sh"),
        arguments: ["-c", """
        (
            printf ready > "$1"
            for attempt in 1 2 3 4 5 6 7 8 9 10; do
                if [ -f "$2" ]; then
                    printf escaped > "$3"
                    break
                fi
                /bin/sleep 0.05
            done
        ) &
        while [ ! -f "$1" ]; do /bin/sleep 0.01; done
        printf complete
        """, "read-group-fixture", ready.path, released.path, escaped.path],
        timeout: 2
    )
    try #require(FileManager.default.fileExists(atPath: ready.path))
    #expect(result.status == 0 && result.stdout == Data("complete".utf8))
    // The worker has already started and can act only after the call returned.
    try Data().write(to: released)
    for _ in 0..<20 {
        if FileManager.default.fileExists(atPath: escaped.path) { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(!FileManager.default.fileExists(atPath: escaped.path))
}

@Test func liveBackendsWhenRequested() async throws {
    guard let root = ProcessInfo.processInfo.environment["RESOURCE_LIVE_CHECKOUT"] else { return }
    let cli = ReadOnlyCLI(root: URL(fileURLWithPath: root))
    #expect(try await cli.status().health_score != nil)
    let sample = try checkout(); defer { try? FileManager.default.removeItem(at: sample) }
    let item = sample.appendingPathComponent("测试; 文件.txt")
    try Data("fixture".utf8).write(to: item)
    let report = try await cli.analyze(sample)
    #expect(report.scan_status == "complete")
    #expect(report.entries?.contains(where: { $0.name == item.lastPathComponent }) == true)
    #expect(try await cli.applications().apps.isEmpty == false)
}
