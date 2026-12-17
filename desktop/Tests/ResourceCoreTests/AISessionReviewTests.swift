import Darwin
import Foundation
import Testing
@testable import ResourceCore

// F015 / F136 · 只读会话审查。所有夹具都位于临时目录；测试不读取真实 HOME，
// 不写入宿主会话，也不依赖 UI。

private func makeRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("ai-session-review-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    return root
}

private func writeBytes(_ data: Data, at url: URL, modified: Date? = nil) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
    if let modified {
        try fm.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }
}

private func writeText(_ text: String, at url: URL, modified: Date? = nil) throws {
    try writeBytes(Data(text.utf8), at: url, modified: modified)
}

private func expectDate(_ actual: Date?, _ expected: Date, tolerance: TimeInterval = 0.05) {
    guard let actual else {
        Issue.record("预期有时间，实际为 nil")
        return
    }
    #expect(abs(actual.timeIntervalSince(expected)) < tolerance)
}

private func allStrings(in value: Any) -> [String] {
    if let string = value as? String { return [string] }
    let mirror = Mirror(reflecting: value)
    switch mirror.displayStyle {
    case .optional:
        guard let child = mirror.children.first else { return [] }
        return allStrings(in: child.value)
    case .collection, .set, .struct, .class, .enum, .tuple:
        return mirror.children.flatMap { allStrings(in: $0.value) }
    default:
        return []
    }
}

// MARK: - 固定根、工具归属与元数据

@Test func scansFixedRootsOnlyJSONLWithToolAttributionAndMetadata() throws {
    let fm = FileManager.default
    let root = try makeRoot()
    defer { try? fm.removeItem(at: root) }

    let t1 = Date(timeIntervalSince1970: 1_700_000_000)
    let t2 = Date(timeIntervalSince1970: 1_700_100_000)
    let t3 = Date(timeIntervalSince1970: 1_700_200_000)
    let t4 = Date(timeIntervalSince1970: 1_700_300_000)

    let claudeNested = root.appendingPathComponent(".claude/projects/alpha/nested/session-a.jsonl")
    let claudeTop = root.appendingPathComponent(".claude/projects/top.jsonl")
    let notes = root.appendingPathComponent(".claude/projects/notes.txt")
    let upper = root.appendingPathComponent(".claude/projects/upper.JSONL")
    let codexNested = root.appendingPathComponent(".codex/sessions/2025/01/rollout-b.jsonl")
    let codexArchived = root.appendingPathComponent(".codex/archived_sessions/old.jsonl")
    let ignoredOther = root.appendingPathComponent(".codex/other/ignored.jsonl")

    let claudeNestedData = Data(repeating: 0x41, count: 120)
    let codexNestedData = Data(repeating: 0x43, count: 200)
    try writeBytes(claudeNestedData, at: claudeNested, modified: t1)
    try writeBytes(Data(repeating: 0x42, count: 15), at: claudeTop, modified: t2)
    try writeText("not a session", at: notes, modified: t2)
    try writeText("upper", at: upper, modified: t2)
    try writeBytes(codexNestedData, at: codexNested, modified: t3)
    try writeBytes(Data(repeating: 0x44, count: 50), at: codexArchived, modified: t4)
    try writeBytes(Data(repeating: 0x45, count: 77), at: ignoredOther, modified: t2)

    let report = AISessionReview.retention(
        days: 0,
        now: Date(timeIntervalSince1970: 1_701_000_000),
        root: root
    )

    #expect(report.incomplete.isEmpty)
    #expect(report.retentionDays == 0)
    #expect(report.scannedCount == 4)
    #expect(report.scannedBytes == 385)
    #expect(report.candidates.count == 4)
    #expect(report.candidateBytes == 385)
    #expect(report.candidates.map(\.id) == [
        ".claude/projects/alpha/nested/session-a.jsonl",
        ".claude/projects/top.jsonl",
        ".codex/archived_sessions/old.jsonl",
        ".codex/sessions/2025/01/rollout-b.jsonl"
    ])

    let byID = Dictionary(uniqueKeysWithValues: report.candidates.map { ($0.id, $0) })
    #expect(byID[".claude/projects/alpha/nested/session-a.jsonl"]?.tool == "Claude Code")
    #expect(byID[".claude/projects/top.jsonl"]?.source == ".claude/projects")
    #expect(byID[".codex/sessions/2025/01/rollout-b.jsonl"]?.tool == "Codex")
    #expect(byID[".codex/sessions/2025/01/rollout-b.jsonl"]?.source == ".codex/sessions")
    #expect(byID[".codex/archived_sessions/old.jsonl"]?.tool == "Codex")
    #expect(byID[".codex/archived_sessions/old.jsonl"]?.source == ".codex/archived_sessions")
    #expect(byID[".claude/projects/alpha/nested/session-a.jsonl"]?.logicalBytes == 120)
    #expect(byID[".codex/sessions/2025/01/rollout-b.jsonl"]?.logicalBytes == 200)
    expectDate(byID[".claude/projects/alpha/nested/session-a.jsonl"]?.lastModified, t1)
    expectDate(byID[".codex/sessions/2025/01/rollout-b.jsonl"]?.lastModified, t3)
    #expect(byID[".claude/projects/notes.txt"] == nil)
    #expect(byID[".claude/projects/upper.JSONL"] == nil)
    #expect(byID[".codex/other/ignored.jsonl"] == nil)

    // 只读：内容与修改时间保持不变。
    #expect(try Data(contentsOf: claudeNested) == claudeNestedData)
    #expect(try Data(contentsOf: codexNested) == codexNestedData)
    let attributes = try fm.attributesOfItem(atPath: claudeNested.path)
    expectDate(attributes[.modificationDate] as? Date, t1)
}

// MARK: - 保留期过滤与字节累加

@Test func retentionFiltersAtBoundaryAndHandlesNonPositiveDays() throws {
    let fm = FileManager.default
    let root = try makeRoot()
    defer { try? fm.removeItem(at: root) }

    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let boundary = now.addingTimeInterval(-30 * 86_400)
    let newer = boundary.addingTimeInterval(1)
    let older = now.addingTimeInterval(-45 * 86_400)
    let future = now.addingTimeInterval(3_600)

    let boundaryURL = root.appendingPathComponent(".claude/projects/boundary.jsonl")
    let newerURL = root.appendingPathComponent(".claude/projects/newer.jsonl")
    let olderURL = root.appendingPathComponent(".codex/sessions/older.jsonl")
    let futureURL = root.appendingPathComponent(".codex/sessions/future.jsonl")
    let boundaryData = Data(repeating: 0x31, count: 10)
    try writeBytes(boundaryData, at: boundaryURL, modified: boundary)
    try writeBytes(Data(repeating: 0x32, count: 20), at: newerURL, modified: newer)
    try writeBytes(Data(repeating: 0x33, count: 30), at: olderURL, modified: older)
    try writeBytes(Data(repeating: 0x34, count: 40), at: futureURL, modified: future)

    let report = AISessionReview.retention(days: 30, now: now, root: root)
    #expect(report.retentionDays == 30)
    #expect(report.incomplete.isEmpty)
    #expect(report.scannedCount == 4)
    #expect(report.scannedBytes == 100)
    #expect(report.candidates.map(\.id) == [
        ".claude/projects/boundary.jsonl",
        ".codex/sessions/older.jsonl"
    ])
    #expect(report.candidates.allSatisfy { $0.lastModified != nil })
    #expect(report.candidateBytes == 40)
    #expect(try Data(contentsOf: boundaryURL) == boundaryData)

    let zero = AISessionReview.retention(days: 0, now: now, root: root)
    #expect(zero.retentionDays == 0)
    #expect(zero.scannedCount == 4)
    #expect(zero.candidates.map(\.id) == [
        ".claude/projects/boundary.jsonl",
        ".claude/projects/newer.jsonl",
        ".codex/sessions/older.jsonl"
    ])
    #expect(zero.candidateBytes == 60)

    let negative = AISessionReview.retention(days: -5, now: now, root: root)
    #expect(negative.retentionDays == 0)
    #expect(negative.candidates == zero.candidates)
    #expect(negative.candidateBytes == zero.candidateBytes)
    #expect(negative.scannedCount == zero.scannedCount)
}

@Test func retentionReportExcludesMissingModifiedTimeAndSaturatesBytes() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let records = [
        AISessionReview.SessionRecord(
            id: "z-nil", tool: "Codex", source: ".codex/sessions",
            lastModified: nil, logicalBytes: 5
        ),
        AISessionReview.SessionRecord(
            id: "a-old", tool: "Codex", source: ".codex/sessions",
            lastModified: now.addingTimeInterval(-31 * 86_400), logicalBytes: 7
        ),
        AISessionReview.SessionRecord(
            id: "b-boundary", tool: "Claude Code", source: ".claude/projects",
            lastModified: now.addingTimeInterval(-30 * 86_400), logicalBytes: 3
        ),
        AISessionReview.SessionRecord(
            id: "c-new", tool: "Claude Code", source: ".claude/projects",
            lastModified: now.addingTimeInterval(-30 * 86_400 + 1), logicalBytes: 11
        )
    ]

    let report = AISessionReview.retentionReport(
        days: 30, now: now, records: records, incomplete: ["示例说明"]
    )
    #expect(report.retentionDays == 30)
    #expect(report.scannedCount == 4)
    #expect(report.scannedBytes == 26)
    #expect(report.candidates.map(\.id) == ["b-boundary", "a-old"])
    #expect(report.candidateBytes == 10)
    #expect(report.incomplete == ["示例说明"])

    let saturated = AISessionReview.retentionReport(
        days: -1,
        now: now,
        records: [
            AISessionReview.SessionRecord(
                id: "a", tool: "Claude Code", source: ".claude/projects",
                lastModified: now.addingTimeInterval(-1), logicalBytes: .max
            ),
            AISessionReview.SessionRecord(
                id: "b", tool: "Claude Code", source: ".claude/projects",
                lastModified: now.addingTimeInterval(-1), logicalBytes: 10
            )
        ],
        incomplete: []
    )
    #expect(saturated.retentionDays == 0)
    #expect(saturated.scannedCount == 2)
    #expect(saturated.scannedBytes == .max)
    #expect(saturated.candidates.count == 2)
    #expect(saturated.candidateBytes == .max)
}

// MARK: - 符号链接与特殊文件

@Test func symlinksAndSpecialFilesAreSkippedWithoutReadingExternals() throws {
    let fm = FileManager.default
    let root = try makeRoot()
    defer { try? fm.removeItem(at: root) }

    let outside = root.appendingPathComponent("outside", isDirectory: true)
    try fm.createDirectory(at: outside, withIntermediateDirectories: true)
    let secretFile = outside.appendingPathComponent("secret.jsonl")
    let secretData = Data("{\"cwd\":\"/definitely/missing/private\"}\n".utf8)
    try writeBytes(secretData, at: secretFile, modified: Date(timeIntervalSince1970: 1_600_000_000))

    let projects = root.appendingPathComponent(".claude/projects", isDirectory: true)
    try fm.createDirectory(at: projects, withIntermediateDirectories: true)
    let good = projects.appendingPathComponent("good.jsonl")
    let goodData = Data("{\"cwd\":\"/tmp\"}\n".utf8)
    try writeBytes(goodData, at: good, modified: Date(timeIntervalSince1970: 1_700_000_000))

    try fm.createSymbolicLink(at: projects.appendingPathComponent("link.jsonl"), withDestinationURL: secretFile)
    try fm.createSymbolicLink(at: projects.appendingPathComponent("linked-dir"), withDestinationURL: outside)
    let fifo = projects.appendingPathComponent("pipe.jsonl")
    try #require(mkfifo(fifo.path, 0o600) == 0)

    let codex = root.appendingPathComponent(".codex", isDirectory: true)
    try fm.createDirectory(at: codex, withIntermediateDirectories: true)
    try fm.createSymbolicLink(
        at: codex.appendingPathComponent("archived_sessions"),
        withDestinationURL: outside
    )

    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let report = AISessionReview.retention(days: 0, now: now, root: root)
    #expect(report.scannedCount == 1)
    #expect(report.candidates.map(\.id) == [".claude/projects/good.jsonl"])
    #expect(report.candidates.first?.logicalBytes == UInt64(goodData.count))
    #expect(report.candidateBytes == UInt64(goodData.count))
    #expect(report.incomplete.contains { $0.contains("符号链接") })
    #expect(!report.incomplete.contains { $0.contains("secret.jsonl") })
    #expect(try Data(contentsOf: secretFile) == secretData)

    let missing = AISessionReview.missingProjects(root: root)
    #expect(missing.missing.isEmpty)
    #expect(missing.checked == 1)
    #expect(missing.unknown == 0)
    #expect(missing.incomplete.contains { $0.contains("符号链接") })
    #expect(!missing.incomplete.contains { $0.contains("secret.jsonl") })
    #expect(try Data(contentsOf: secretFile) == secretData)
}

// MARK: - 不可读目录、上限、取消

@Test func unreadableDirectoryIsReportedWhileGoodSessionsRemain() throws {
    let fm = FileManager.default
    let root = try makeRoot()
    let blocked = root.appendingPathComponent(".claude/projects/blocked", isDirectory: true)
    defer {
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: blocked.path)
        try? fm.removeItem(at: root)
    }

    let good1 = root.appendingPathComponent(".claude/projects/good.jsonl")
    let good2 = root.appendingPathComponent(".codex/sessions/nested/good2.jsonl")
    let hidden = blocked.appendingPathComponent("hidden.jsonl")
    try writeBytes(Data(repeating: 1, count: 8), at: good1, modified: Date(timeIntervalSince1970: 1_700_000_000))
    try writeBytes(Data(repeating: 2, count: 16), at: good2, modified: Date(timeIntervalSince1970: 1_700_000_000))
    try writeBytes(Data(repeating: 3, count: 32), at: hidden, modified: Date(timeIntervalSince1970: 1_600_000_000))
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: blocked.path)

    let report = AISessionReview.retention(
        days: 30,
        now: Date(timeIntervalSince1970: 1_800_000_000),
        root: root
    )
    #expect(report.scannedCount == 2)
    #expect(report.scannedBytes == 24)
    #expect(Set(report.candidates.map(\.id)) == [
        ".claude/projects/good.jsonl",
        ".codex/sessions/nested/good2.jsonl"
    ])
    #expect(!report.incomplete.isEmpty)
    #expect(report.incomplete.allSatisfy { $0.contains("无法读取") })
}

@Test func entryTimeAndCancellationLimitsAreReported() async throws {
    let fm = FileManager.default
    let root = try makeRoot()
    defer { try? fm.removeItem(at: root) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    for name in ["a.jsonl", "b.jsonl", "c.jsonl"] {
        try writeBytes(
            Data(repeating: 0x35, count: 4),
            at: root.appendingPathComponent(".claude/projects/\(name)"),
            modified: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    let limited = AISessionReview.retention(
        days: 0,
        now: now,
        root: root,
        limits: .init(maxEntries: 1)
    )
    #expect(limited.scannedCount == 1)
    #expect(limited.incomplete.contains { $0.contains("条目上限") })

    let timedOut = AISessionReview.retention(
        days: 0,
        now: now,
        root: root,
        limits: .init(timeLimit: .zero)
    )
    #expect(timedOut.scannedCount == 0)
    #expect(timedOut.incomplete.contains { $0.contains("时间上限") })

    let missingRoot = root.appendingPathComponent("absent", isDirectory: true)
    let absent = AISessionReview.retention(days: 30, now: now, root: missingRoot)
    #expect(absent.scannedCount == 0)
    #expect(absent.candidates.isEmpty)
    #expect(!absent.incomplete.isEmpty)

    let cancelled = await Task.detached { () -> AISessionReview.RetentionReport in
        withUnsafeCurrentTask { $0?.cancel() }
        return AISessionReview.retention(days: 30, now: now, root: root)
    }.value
    #expect(cancelled.scannedCount == 0)
    #expect(cancelled.incomplete.contains { $0.contains("取消") })
}

@Test func emptyRootIsCompleteButMissingFixedRootsStayReadable() throws {
    let fm = FileManager.default
    let root = try makeRoot()
    defer { try? fm.removeItem(at: root) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    let retention = AISessionReview.retention(days: 30, now: now, root: root)
    #expect(retention.scannedCount == 0)
    #expect(retention.scannedBytes == 0)
    #expect(retention.candidates.isEmpty)
    #expect(retention.candidateBytes == 0)
    #expect(retention.incomplete.isEmpty)

    let missing = AISessionReview.missingProjects(root: root)
    #expect(missing.missing.isEmpty)
    #expect(missing.checked == 0)
    #expect(missing.unknown == 0)
    #expect(missing.incomplete.isEmpty)
}

// MARK: - 找不到项目文件夹的对话

@Test func missingProjectsSeparatesCheckedUnknownMissingAndNeverLeaksContent() throws {
    let fm = FileManager.default
    let root = try makeRoot()
    let blockedDir = root.appendingPathComponent("blocked-project", isDirectory: true)
    defer {
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: blockedDir.path)
        try? fm.removeItem(at: root)
    }

    let existingProject = root.appendingPathComponent("existing-project", isDirectory: true)
    let missingProjectA = root.appendingPathComponent("missing-project-a").path
    let missingProjectB = root.appendingPathComponent("missing-project-b").path
    let blockedChild = blockedDir.appendingPathComponent("inside").path
    try fm.createDirectory(at: existingProject, withIntermediateDirectories: true)
    try fm.createDirectory(at: blockedDir, withIntermediateDirectories: true)
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: blockedDir.path)

    let projects = root.appendingPathComponent(".claude/projects", isDirectory: true)
    let sessions = root.appendingPathComponent(".codex/sessions", isDirectory: true)
    let archived = root.appendingPathComponent(".codex/archived_sessions", isDirectory: true)
    let t = Date(timeIntervalSince1970: 1_700_000_000)

    // Claude Code：首行不是 cwd，第二行顶层 cwd 指向存在目录。
    let claudeExists = projects.appendingPathComponent("exists.jsonl")
    try writeText(
        """
        {"type":"meta","note":"PRIVATE-CONTENT earlier line"}
        {"cwd":"\(existingProject.path)","message":"PRIVATE-CONTENT body"}

        """,
        at: claudeExists, modified: t
    )
    // 同一个缺失项目路径的多个会话各自保留条目，id 唯一。
    let claudeMissingA1 = projects.appendingPathComponent("missing-a-1.jsonl")
    try writeText("{\"cwd\":\"\(missingProjectA)\"}\n", at: claudeMissingA1, modified: t)
    let claudeMissingA2 = projects.appendingPathComponent("missing-a-2.jsonl")
    try writeText("{\"cwd\":\"\(missingProjectA)\"}\n", at: claudeMissingA2, modified: t)
    let claudeMissingB = projects.appendingPathComponent("missing-b.jsonl")
    try writeText("{\"cwd\":\"\(missingProjectB)\"}\n", at: claudeMissingB, modified: t)

    // unknown：无 cwd、坏 JSON、相对路径、含 NUL、cwd 在 64 KB 之后。
    try writeText(
        "{\"type\":\"summary\",\"text\":\"PRIVATE-CONTENT only\"}\n",
        at: projects.appendingPathComponent("no-cwd.jsonl"), modified: t
    )
    try writeText(
        "{oops PRIVATE-CONTENT\n",
        at: projects.appendingPathComponent("bad.jsonl"), modified: t
    )
    try writeText(
        "{\"cwd\":\"relative/path\"}\n",
        at: projects.appendingPathComponent("relative.jsonl"), modified: t
    )
    try writeText(
        "{\"cwd\":\"/tmp/bad\\u0000path\"}\n",
        at: projects.appendingPathComponent("nul.jsonl"), modified: t
    )
    let filler = String(repeating: "a", count: 70_000)
    try writeText(
        "{\"msg\":\"PRIVATE-CONTENT \(filler)\"}\n{\"cwd\":\"\(missingProjectA)\"}\n",
        at: projects.appendingPathComponent("after-cap.jsonl"), modified: t
    )
    // stat 遇到 EACCES：计入 unknown，而不是 missing。
    try writeText(
        "{\"cwd\":\"\(blockedChild)\"}\n",
        at: projects.appendingPathComponent("blocked.jsonl"), modified: t
    )
    // 非 jsonl 不读取。
    try writeText(
        "{\"cwd\":\"\(missingProjectA)\"}\n",
        at: projects.appendingPathComponent("notes.txt"), modified: t
    )

    // 符号链接会话：不读取，也不进入 missing/checked/unknown。
    let outsideSession = root.appendingPathComponent("outside-session.jsonl")
    let outsideData = Data("{\"cwd\":\"\(missingProjectB)\"}\n".utf8)
    try writeBytes(outsideData, at: outsideSession, modified: t)
    try fm.createSymbolicLink(
        at: projects.appendingPathComponent("link.jsonl"),
        withDestinationURL: outsideSession
    )

    // Codex：payload.cwd 存在、缺失、无 cwd，以及 archived_sessions。
    let codexExists = sessions.appendingPathComponent("2025/rollout-exists.jsonl")
    try writeText(
        "{\"payload\":{\"cwd\":\"\(existingProject.path)\",\"text\":\"PRIVATE-CONTENT\"}}\n",
        at: codexExists, modified: t
    )
    let codexMissing = sessions.appendingPathComponent("2025/rollout-missing.jsonl")
    try writeText(
        "{\"payload\":{\"cwd\":\"\(missingProjectA)\"}}\n",
        at: codexMissing, modified: t
    )
    try writeText(
        "{\"payload\":{\"id\":\"x\",\"text\":\"PRIVATE-CONTENT\"}}\n",
        at: sessions.appendingPathComponent("no-cwd.jsonl"), modified: t
    )
    let archivedMissing = archived.appendingPathComponent("archived-missing.jsonl")
    try writeText(
        "{\"payload\":{\"cwd\":\"\(missingProjectB)\"}}\n",
        at: archivedMissing, modified: t
    )

    let snapshot = try Data(contentsOf: claudeExists)
    let report = AISessionReview.missingProjects(root: root)

    #expect(report.checked == 7)
    #expect(report.unknown == 7)
    #expect(report.missing.count == 5)
    #expect(report.incomplete.contains { $0.contains("符号链接") })
    #expect(report.missing.map(\.id) == [
        ".claude/projects/missing-a-1.jsonl",
        ".claude/projects/missing-a-2.jsonl",
        ".claude/projects/missing-b.jsonl",
        ".codex/sessions/2025/rollout-missing.jsonl",
        ".codex/archived_sessions/archived-missing.jsonl"
    ])
    #expect(report.missing.map(\.tool) == [
        "Claude Code", "Claude Code", "Claude Code", "Codex", "Codex"
    ])
    #expect(report.missing.map(\.projectPath) == [
        missingProjectA, missingProjectA, missingProjectB, missingProjectA, missingProjectB
    ])
    #expect(report.missing.allSatisfy { $0.lastModified != nil && $0.logicalBytes != nil })
    #expect(!report.missing.contains { $0.id.contains("link.jsonl") })

    // 任何字段（含 incomplete 与 id）都不能出现对话正文标记。
    let surfaced = allStrings(in: report)
    #expect(!surfaced.isEmpty)
    #expect(surfaced.allSatisfy { !$0.contains("PRIVATE-CONTENT") })

    // 只读且不跟随符号链接：夹具与指向文件的内容不变。
    #expect(try Data(contentsOf: claudeExists) == snapshot)
    #expect(try Data(contentsOf: outsideSession) == outsideData)
}
