import Darwin
import Foundation
import Testing
@testable import ResourceCore

// F028 · 启动项只读清单。所有用例都把来源指向临时 fixture 目录；自动化不读取
// 宿主 LaunchAgents / LaunchDaemons，不派生进程，不执行 plist 引用的程序。

private func fixtureRoot() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("startup-inventory-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    return dir
}

private func makeSource(_ domain: StartupDomain, in root: URL) throws -> StartupInventorySource {
    let dir = root.appendingPathComponent(domain.rawValue, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    return StartupInventorySource(domain: domain, root: dir)
}

private func writePlist(label: String, program: String, at url: URL) throws {
    let xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
      <key>Label</key><string>\(label)</string>
      <key>ProgramArguments</key>
      <array><string>\(program)</string></array>
      <key>EnvironmentVariables</key>
      <dict><key>SECRET_TOKEN</key><string>do-not-surface</string></dict>
    </dict>
    </plist>
    """
    try Data(xml.utf8).write(to: url)
}

@Test func validPlistsAreGroupedByDomainAndRunningStaysUnverified() async throws {
    let root = try fixtureRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let user = try makeSource(.userAgent, in: root)
    let agent = try makeSource(.localAgent, in: root)
    let daemon = try makeSource(.localDaemon, in: root)

    try writePlist(label: "dev.example.editor", program: "/unused/editor",
                    at: user.root.appendingPathComponent("editor.plist"))
    try writePlist(label: "dev.example.helper", program: "/unused/helper",
                    at: agent.root.appendingPathComponent("helper.plist"))
    try writePlist(label: "dev.example.daemon", program: "/unused/daemon",
                    at: daemon.root.appendingPathComponent("daemon.plist"))

    let report = try await StartupInventoryReader.inventory(sources: [user, agent, daemon])
    #expect(report.complete)
    #expect(report.items.count == 3)
    #expect(report.items.allSatisfy { $0.state == .configPresent && $0.running == .unverified })
    #expect(Set(report.items.map(\.label)) == ["dev.example.editor", "dev.example.helper", "dev.example.daemon"])
    #expect(Set(report.items.map(\.domain)) == [.userAgent, .localAgent, .localDaemon])
    #expect(report.sources.allSatisfy { $0.outcome == .readComplete })
    // 模型不保留被引用程序路径或环境变量。
    #expect(!Mirror(reflecting: report.items[0]).children.contains { $0.label == "programArguments" })
}

@Test func emptyExistingDirectoryStaysCompleteAndIsNotMarkedMissing() async throws {
    let root = try fixtureRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let sources = try [makeSource(.userAgent, in: root), makeSource(.localAgent, in: root),
                       makeSource(.localDaemon, in: root)]

    let report = try await StartupInventoryReader.inventory(sources: sources)
    #expect(report.complete)
    #expect(report.items.isEmpty)
    #expect(report.sources.allSatisfy { $0.outcome == .readComplete && $0.itemCount == 0 })
}

@Test func missingDirectoryIsReportedInsteadOfCoercedToEmptyComplete() async throws {
    let root = try fixtureRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let missing = StartupInventorySource(domain: .userAgent, root: root.appendingPathComponent("absent", isDirectory: true))

    let report = try await StartupInventoryReader.inventory(sources: [missing])
    #expect(!report.complete)
    #expect(report.items.isEmpty)
    #expect(report.sources.first?.outcome == .directoryMissing)
    #expect(report.sources.first?.itemCount == 0)
}

@Test func partialReadSurfacesBadBlockedAndLinkedEntriesWithoutFollowingLinks() async throws {
    let root = try fixtureRoot(); defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        try? FileManager.default.removeItem(at: root)
    }
    let source = try makeSource(.localAgent, in: root)
    let outside = root.appendingPathComponent("outside", isDirectory: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
    let secret = outside.appendingPathComponent("secret.txt")
    try Data("outside-body".utf8).write(to: secret)

    // 可正常解析的配置。
    try writePlist(label: "dev.example.good", program: "/unused/good",
                    at: source.root.appendingPathComponent("good.plist"))
    // 损坏 plist。
    try Data("not a plist".utf8).write(to: source.root.appendingPathComponent("broken.plist"))
    // 权限不可读的配置。
    let blocked = source.root.appendingPathComponent("blocked.plist")
    try writePlist(label: "dev.example.blocked", program: "/unused/blocked", at: blocked)
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: blocked.path)
    // 指向目录外的符号链接：不得跟随。
    try FileManager.default.createSymbolicLink(
        at: source.root.appendingPathComponent("link.plist"), withDestinationURL: secret
    )
    // 子目录与非 plist 文件：跳过并记为部分读取。
    let nested = source.root.appendingPathComponent("nested", isDirectory: true)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
    try Data("notes".utf8).write(to: source.root.appendingPathComponent("notes.txt"))

    let report = try await StartupInventoryReader.inventory(sources: [source])
    #expect(!report.complete)
    #expect(report.sources.first?.outcome == .partiallyRead)

    let good = try #require(report.items.first { $0.label == "dev.example.good" })
    #expect(good.state == .configPresent)
    let broken = try #require(report.items.first { $0.fileName == "broken.plist" })
    #expect(broken.state == .malformedPlist && broken.label == nil)
    let blockedItem = try #require(report.items.first { $0.fileName == "blocked.plist" })
    #expect(blockedItem.state == .unreadable)
    // 符号链接与外部文件没有进入清单，外部文件内容原样保留。
    #expect(!report.items.contains { $0.fileName == "link.plist" })
    #expect(try Data(contentsOf: secret) == Data("outside-body".utf8))
}

@Test func unreadableDirectoryReportsFailureRatherThanEmptyResult() async throws {
    let root = try fixtureRoot(); defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        try? FileManager.default.removeItem(at: root)
    }
    let source = try makeSource(.localDaemon, in: root)
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: source.root.path)

    let report = try await StartupInventoryReader.inventory(sources: [source])
    #expect(!report.complete)
    guard case .unreadable = report.sources.first?.outcome else {
        throw ExpectationFailure("期望不可读结论，实际 \(String(describing: report.sources.first?.outcome))")
    }
    #expect(report.items.isEmpty)
}

@Test func referencedProgramIsNeverExecutedDuringInventory() async throws {
    let root = try fixtureRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let source = try makeSource(.userAgent, in: root)
    let marker = root.appendingPathComponent("marker")
    let script = root.appendingPathComponent("would-run.sh")
    let scriptBody = "#!/bin/sh\necho ran > \"\(marker.path)\"\n"
    try Data(scriptBody.utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)

    try writePlist(label: "dev.example.sideeffect", program: script.path,
                    at: source.root.appendingPathComponent("sideeffect.plist"))

    _ = try await StartupInventoryReader.inventory(sources: [source])
    #expect(!FileManager.default.fileExists(atPath: marker.path))
    // 脚本本身原样保留，未被打开执行。
    #expect(try Data(contentsOf: script) == Data(scriptBody.utf8))
}

@Test func cancellationPropagatesWithoutPartialResult() async throws {
    let root = try fixtureRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let source = try makeSource(.userAgent, in: root)
    try writePlist(label: "dev.example.cancelled", program: "/unused/cancelled",
                   at: source.root.appendingPathComponent("cancelled.plist"))

    let task = Task { try await StartupInventoryReader.inventory(sources: [source]) }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
}

@Test func expiredBudgetMarksUnreadSourcesAsExpired() async throws {
    let root = try fixtureRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let sources = try [makeSource(.userAgent, in: root), makeSource(.localAgent, in: root)]

    let report = try await StartupInventoryReader.inventory(sources: sources, budget: 0)
    #expect(!report.complete)
    #expect(report.items.isEmpty)
    #expect(report.sources.allSatisfy { $0.outcome == .expired })
}

@Test func oversizedPlistIsBoundedAndReportedUnreadable() async throws {
    let root = try fixtureRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let source = try makeSource(.localAgent, in: root)
    let big = source.root.appendingPathComponent("big.plist")
    // 超过单文件读取上限；盘点器必须有界读取并按不可读处理，不整体读入内存。
    try Data(repeating: 65, count: 300 * 1024).write(to: big)

    let report = try await StartupInventoryReader.inventory(sources: [source])
    #expect(!report.complete)
    let item = try #require(report.items.first { $0.fileName == "big.plist" })
    #expect(item.state == .unreadable)
    #expect(report.sources.first?.outcome == .partiallyRead)
}

@Test func fifoIsSkippedWithoutBlocking() async throws {
    let root = try fixtureRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let source = try makeSource(.localDaemon, in: root)
    let pipe = source.root.appendingPathComponent("pipe.plist")
    #expect(mkfifo(pipe.path, 0o600) == 0)

    let started = Date()
    let report = try await StartupInventoryReader.inventory(sources: [source])
    // O_NONBLOCK 打开 + fstat 非常规文件判定：不得阻塞在命名管道上。
    #expect(Date().timeIntervalSince(started) < 2)
    #expect(!report.complete)
    #expect(!report.items.contains { $0.fileName == "pipe.plist" })
    #expect(report.sources.first?.outcome == .partiallyRead)
}

private struct ExpectationFailure: Error {
    init(_ message: String) { self.message = message }
    let message: String
}
