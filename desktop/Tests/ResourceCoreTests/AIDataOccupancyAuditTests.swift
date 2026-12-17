import Foundation
import Testing
@testable import ResourceCore

// F016 · 运行中数据保护（只读切片）。所有夹具都在临时 root 下，只注入探针，
// 不调用 local()，不读取真实 HOME，不执行 lsof，也不退出或修改任何进程。

private struct ExpectedTarget {
    let tool: String
    let path: String
}

private let expectedTargets: [ExpectedTarget] = [
    ExpectedTarget(tool: "Claude Code", path: ".claude/projects"),
    ExpectedTarget(tool: "Claude Code", path: ".claude/worktrees"),
    ExpectedTarget(tool: "Codex", path: ".codex/sessions"),
    ExpectedTarget(tool: "Codex", path: ".codex/worktrees"),
    ExpectedTarget(tool: "Codex", path: ".codex/archived_sessions"),
    ExpectedTarget(tool: "Cursor", path: "Library/Application Support/Cursor/User/workspaceStorage")
]

private actor ProbeLog {
    var calls: [URL] = []
    var deadlines: [TimeInterval] = []

    func record(_ url: URL, deadline: TimeInterval) {
        calls.append(url)
        deadlines.append(deadline)
    }
}

private func makeRoot(prefix: String = "ai-occupancy") throws -> URL {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    return root
}

private func makeDirectory(_ root: URL, _ relativePath: String) throws {
    try FileManager.default.createDirectory(
        at: root.appendingPathComponent(relativePath, isDirectory: true),
        withIntermediateDirectories: true
    )
}

private func allStrings(in value: Any) -> [String] {
    if let string = value as? String { return [string] }
    let mirror = Mirror(reflecting: value)
    switch mirror.displayStyle {
    case .optional:
        guard let child = mirror.children.first else { return [] }
        return allStrings(in: child.value)
    case .collection, .set, .struct, .class, .tuple, .enum:
        return mirror.children.flatMap { allStrings(in: $0.value) }
    default:
        return []
    }
}

private func fixtureProbeResult(for url: URL, root: URL) -> CandidateEvidence.OpenHandles {
    let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
    let relative = url.path.hasPrefix(prefix) ? String(url.path.dropFirst(prefix.count)) : url.path
    switch relative {
    case ".claude/projects":
        return .found
    case ".claude/worktrees":
        return .notObserved
    case ".codex/sessions":
        return .unknown(.timeout)
    case "Library/Application Support/Cursor/User/workspaceStorage":
        return .unknown(.unavailable)
    default:
        return .found
    }
}

// MARK: - 固定目标、状态映射与顺序

@Test func fixedTargetsMapInjectedStatesAndKeepStableOrder() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let existingPaths = [
        ".claude/projects",
        ".claude/worktrees",
        ".codex/sessions",
        "Library/Application Support/Cursor/User/workspaceStorage"
    ]
    for path in existingPaths { try makeDirectory(root, path) }

    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let deadlineSeconds: Double = 6
    let before = ProcessInfo.processInfo.systemUptime
    let log = ProbeLog()
    let report = await AIDataOccupancyAudit.scan(
        root: root,
        deadlineSeconds: deadlineSeconds,
        now: now
    ) { url, deadline in
        await log.record(url, deadline: deadline)
        return fixtureProbeResult(for: url, root: root)
    }

    let calls = await log.calls
    let deadlines = await log.deadlines
    #expect(calls.count == existingPaths.count)
    #expect(calls.map(\.path) == existingPaths.map {
        root.appendingPathComponent($0, isDirectory: true).path
    })
    #expect(deadlines.count == existingPaths.count)
    for deadline in deadlines {
        #expect(deadline > before)
        #expect(deadline <= before + deadlineSeconds + 0.2)
    }

    #expect(report.targets.map(\.id) == expectedTargets.map(\.path))
    #expect(report.targets.map(\.path) == expectedTargets.map(\.path))
    #expect(report.targets.map(\.tool) == expectedTargets.map(\.tool))
    #expect(report.targets[0].status == .inUse("本次在当前用户可见进程中检测到打开项"))
    #expect(report.targets[1].status == .notObserved)
    #expect(report.targets[2].status == .unknown("检查超时"))
    #expect(report.targets[3].status == .pathMissing)
    #expect(report.targets[4].status == .pathMissing)
    #expect(report.targets[5].status == .unknown("工具、权限或返回结果不可用"))
    #expect(report.incomplete.isEmpty)
    #expect(report.checkedAt == now)

    let repeated = await AIDataOccupancyAudit.scan(root: root, deadlineSeconds: deadlineSeconds, now: now) { url, _ in
        fixtureProbeResult(for: url, root: root)
    }
    #expect(repeated == report)
}

@Test func allMissingTargetsArePathMissingWithoutProbing() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let now = Date(timeIntervalSince1970: 1_800_100_000)
    let log = ProbeLog()

    func run(on root: URL) async -> AIDataOccupancyAudit.Report {
        await AIDataOccupancyAudit.scan(root: root, deadlineSeconds: 6, now: now) { url, _ in
            await log.record(url, deadline: 0)
            return .found
        }
    }

    let first = await run(on: root)
    let second = await run(on: root)
    let missingRoot = root.appendingPathComponent("absent-root", isDirectory: true)
    let missingReport = await run(on: missingRoot)
    let calls = await log.calls

    #expect(calls.isEmpty)
    #expect(first.targets.map(\.path) == expectedTargets.map(\.path))
    #expect(first.targets.map(\.tool) == expectedTargets.map(\.tool))
    #expect(first.targets.allSatisfy { $0.status == .pathMissing })
    #expect(!first.targets.contains {
        if case .inUse = $0.status { return true } else { return false }
    })
    #expect(first.incomplete.isEmpty)
    #expect(first.checkedAt == now)
    #expect(first == second)
    #expect(missingReport.targets.allSatisfy { $0.status == .pathMissing })
    #expect(missingReport.incomplete.isEmpty)
}

// MARK: - 符号链接、普通文件与不可读目录

@Test func symlinkAndRegularFileTargetsAreNotFollowedOrProbed() async throws {
    let fm = FileManager.default
    let root = try makeRoot()
    defer { try? fm.removeItem(at: root) }

    let outside = root.appendingPathComponent("SECRET-OUTSIDE-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(
        at: outside.appendingPathComponent("sessions", isDirectory: true),
        withIntermediateDirectories: true
    )
    let secretFile = outside.appendingPathComponent("SECRET-FILE-NAME.txt")
    let secretData = Data("SECRET-FILE-CONTENT".utf8)
    try secretData.write(to: secretFile)

    let claude = root.appendingPathComponent(".claude", isDirectory: true)
    try fm.createDirectory(at: claude, withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: claude.appendingPathComponent("projects"), withDestinationURL: outside)
    try Data("not a directory".utf8).write(to: claude.appendingPathComponent("worktrees"))

    // 父目录 .codex 是符号链接：即使链接目标内有 sessions，也不跟随。
    try fm.createSymbolicLink(at: root.appendingPathComponent(".codex"), withDestinationURL: outside)

    let cursorUser = root.appendingPathComponent("Library/Application Support/Cursor/User", isDirectory: true)
    try fm.createDirectory(at: cursorUser, withIntermediateDirectories: true)
    try fm.createSymbolicLink(
        at: cursorUser.appendingPathComponent("workspaceStorage"),
        withDestinationURL: outside
    )

    let now = Date(timeIntervalSince1970: 1_800_200_000)
    let log = ProbeLog()
    let report = await AIDataOccupancyAudit.scan(root: root, deadlineSeconds: 6, now: now) { url, _ in
        await log.record(url, deadline: 0)
        return .found
    }
    let calls = await log.calls
    #expect(calls.isEmpty)
    #expect(report.targets.map(\.path) == expectedTargets.map(\.path))
    #expect(report.targets.allSatisfy { $0.status == .pathMissing })
    #expect(report.incomplete.count == expectedTargets.count)
    #expect(report.incomplete.allSatisfy { $0.contains("不是真实目录") })
    for target in expectedTargets {
        #expect(report.incomplete.contains { $0.contains(target.path) })
    }
    #expect(report.checkedAt == now)
    #expect(try Data(contentsOf: secretFile) == secretData)

    let surfaced = allStrings(in: report)
    #expect(!surfaced.isEmpty)
    #expect(surfaced.allSatisfy { !$0.contains("SECRET") && !$0.contains(root.path) })

    // 根目录本身是符号链接时同样不跟随。
    let linkedRoot = root.appendingPathComponent("SECRET-ROOT-LINK", isDirectory: true)
    try fm.createSymbolicLink(at: linkedRoot, withDestinationURL: root)
    let linkedReport = await AIDataOccupancyAudit.scan(root: linkedRoot, deadlineSeconds: 6, now: now) { url, _ in
        await log.record(url, deadline: 0)
        return .found
    }
    let allCalls = await log.calls
    #expect(allCalls.isEmpty)
    #expect(linkedReport.targets.allSatisfy { $0.status == .pathMissing })
    #expect(linkedReport.incomplete.contains { $0.contains("根目录不是真实目录") })
    let linkedSurfaced = allStrings(in: linkedReport)
    #expect(linkedSurfaced.allSatisfy { !$0.contains("SECRET") && !$0.contains(root.path) })
}

@Test func unreadableParentDirectoryIsUnknownWithoutProbing() async throws {
    let fm = FileManager.default
    let root = try makeRoot()
    let claude = root.appendingPathComponent(".claude", isDirectory: true)
    defer {
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
        try? fm.removeItem(at: root)
    }
    try fm.createDirectory(
        at: claude.appendingPathComponent("projects", isDirectory: true),
        withIntermediateDirectories: true
    )
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: claude.path)

    let now = Date(timeIntervalSince1970: 1_800_300_000)
    let log = ProbeLog()
    let report = await AIDataOccupancyAudit.scan(root: root, deadlineSeconds: 6, now: now) { url, _ in
        await log.record(url, deadline: 0)
        return .found
    }
    let calls = await log.calls
    #expect(calls.isEmpty)
    #expect(report.targets[0].status == .unknown("固定数据目录不可读取"))
    #expect(report.targets[1].status == .unknown("固定数据目录不可读取"))
    #expect(report.targets[2...5].allSatisfy { $0.status == .pathMissing })
    #expect(report.incomplete.contains { $0.contains(".claude/projects") })
    #expect(report.incomplete.contains { $0.contains(".claude/worktrees") })
    #expect(report.checkedAt == now)
}

// MARK: - 时间预算与取消

@Test func zeroBudgetMarksAllTargetsUnknownWithoutProbing() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try makeDirectory(root, ".claude/projects")

    let now = Date(timeIntervalSince1970: 1_800_400_000)
    let log = ProbeLog()
    let report = await AIDataOccupancyAudit.scan(root: root, deadlineSeconds: 0, now: now) { url, _ in
        await log.record(url, deadline: 0)
        return .found
    }
    let calls = await log.calls
    #expect(calls.isEmpty)
    #expect(report.targets.count == expectedTargets.count)
    #expect(report.targets.allSatisfy { $0.status == .unknown("检查时间预算已耗尽") })
    #expect(report.incomplete.contains { $0.contains("预算") })
    #expect(report.checkedAt == now)
}

@Test func probeConsumingBudgetMarksRemainingTargetsUnknownAndIncomplete() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try makeDirectory(root, ".claude/projects")
    try makeDirectory(root, ".claude/worktrees")
    try makeDirectory(root, ".codex/sessions")

    let now = Date(timeIntervalSince1970: 1_800_500_000)
    let log = ProbeLog()
    let report = await AIDataOccupancyAudit.scan(root: root, deadlineSeconds: 0.05, now: now) { url, _ in
        await log.record(url, deadline: 0)
        try? await Task.sleep(for: .milliseconds(120))
        return .found
    }
    let calls = await log.calls
    #expect(calls.count == 1)
    #expect(report.targets[0].status == .inUse("本次在当前用户可见进程中检测到打开项"))
    for target in report.targets.dropFirst() {
        #expect(target.status == .unknown("检查时间预算已耗尽"))
    }
    #expect(report.incomplete.contains { $0.contains("预算") })
    #expect(report.checkedAt == now)
}

@Test func preCancelledScanMarksAllTargetsUnknownWithoutProbing() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try makeDirectory(root, ".claude/projects")

    let now = Date(timeIntervalSince1970: 1_800_600_000)
    let log = ProbeLog()
    let report = await Task.detached { () -> AIDataOccupancyAudit.Report in
        withUnsafeCurrentTask { $0?.cancel() }
        return await AIDataOccupancyAudit.scan(root: root, deadlineSeconds: 6, now: now) { url, _ in
            await log.record(url, deadline: 0)
            return .found
        }
    }.value
    let calls = await log.calls
    #expect(calls.isEmpty)
    #expect(report.targets.count == expectedTargets.count)
    #expect(report.targets.allSatisfy { $0.status == .unknown("检查已取消") })
    #expect(report.incomplete.contains { $0.contains("取消") })
    #expect(report.checkedAt == now)
}

@Test func cancellationDuringProbeMarksCurrentAndRemainingTargetsUnknown() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try makeDirectory(root, ".claude/projects")
    try makeDirectory(root, ".codex/sessions")

    let now = Date(timeIntervalSince1970: 1_800_700_000)
    let log = ProbeLog()
    let report = await Task.detached { () -> AIDataOccupancyAudit.Report in
        await AIDataOccupancyAudit.scan(root: root, deadlineSeconds: 6, now: now) { url, _ in
            await log.record(url, deadline: 0)
            withUnsafeCurrentTask { $0?.cancel() }
            return .found
        }
    }.value
    let calls = await log.calls
    #expect(calls.count == 1)
    #expect(report.targets.count == expectedTargets.count)
    #expect(report.targets.allSatisfy { $0.status == .unknown("检查已取消") })
    #expect(report.incomplete.contains { $0.contains("取消") })
    #expect(report.checkedAt == now)
}

// MARK: - 报告不包含私有内容

@Test func reportNeverContainsPrivatePathsOrFileNames() async throws {
    let fm = FileManager.default
    let root = try makeRoot(prefix: "SECRET-ROOT")
    defer { try? fm.removeItem(at: root) }
    try makeDirectory(root, ".claude/projects")
    let secretFile = root.appendingPathComponent(".claude/projects/SECRET-FILE-NAME.txt")
    let secretData = Data("SECRET-FILE-CONTENT".utf8)
    try secretData.write(to: secretFile)

    let now = Date(timeIntervalSince1970: 1_800_800_000)
    let report = await AIDataOccupancyAudit.scan(root: root, deadlineSeconds: 6, now: now) { _, _ in
        .unknown(.outputLimit)
    }

    let strings = allStrings(in: report)
    #expect(!strings.isEmpty)
    #expect(strings.allSatisfy { !$0.contains("SECRET") && !$0.contains(root.path) })
    #expect(!String(describing: report).contains("SECRET"))
    #expect(!String(describing: report).contains(root.path))
    #expect(report.targets.allSatisfy { !$0.id.hasPrefix("/") && !$0.path.hasPrefix("/") })
    #expect(report.targets[0].status == .unknown("检查结果超出上限"))
    #expect(report.incomplete.isEmpty)
    #expect(try Data(contentsOf: secretFile) == secretData)
    #expect(report.checkedAt == now)
}
