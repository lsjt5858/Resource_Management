import Darwin
import Foundation
import Testing
@testable import ResourceCore

// F122 · 工具本地历史存档只读盘点。所有夹具位于临时目录；测试不读取真实 HOME，
// 不写入宿主存档，不执行外部命令，不删除任何非夹具文件。

private struct FixtureError: Error {}

private func makeHistoryTempRoot(_ label: String) throws -> URL {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("ai-history-\(label)-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    return root
}

private func writeHistoryBytes(_ data: Data, at url: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
}

private func setHistoryModificationDate(_ date: Date, at url: URL) throws {
    let interval = date.timeIntervalSince1970
    let seconds = Int(interval.rounded(.down))
    let nanos = Int(((interval - Double(seconds)) * 1_000_000_000).rounded())
    let value = timespec(
        tv_sec: seconds + nanos / 1_000_000_000,
        tv_nsec: nanos % 1_000_000_000
    )
    let times = [value, value]
    let result = times.withUnsafeBufferPointer { buffer in
        utimensat(AT_FDCWD, url.path, buffer.baseAddress, 0)
    }
    guard result == 0 else { throw FixtureError() }
}

private func historyModificationDate(of url: URL) throws -> Date {
    var status = stat()
    guard lstat(url.path, &status) == 0 else { throw FixtureError() }
    return Date(
        timeIntervalSince1970:
            TimeInterval(status.st_mtimespec.tv_sec)
            + TimeInterval(status.st_mtimespec.tv_nsec) / 1_000_000_000
    )
}

private func makeHistoryFIFO(at url: URL) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    let result = url.path.withCString { mkfifo($0, 0o600) }
    guard result == 0 else { throw FixtureError() }
}

@Test func historyArchiveScansFixedPathsWithMetadataAndStableOrder() throws {
    let fm = FileManager.default
    let root = try makeHistoryTempRoot("metadata")
    defer { try? fm.removeItem(at: root) }

    let t1 = Date(timeIntervalSince1970: 1_700_100_000)
    let t2 = Date(timeIntervalSince1970: 1_700_200_000)
    let t3 = Date(timeIntervalSince1970: 1_700_300_000)
    let t4 = Date(timeIntervalSince1970: 1_700_400_000)
    let t5 = Date(timeIntervalSince1970: 1_700_500_000)
    let t6 = Date(timeIntervalSince1970: 1_700_600_000)
    let laterDirectoryDate = Date(timeIntervalSince1970: 1_700_900_000)

    let claudeHistory = root.appendingPathComponent(".claude/history.jsonl")
    let claudeHistoryData = Data("SECRET_HISTORY_TOKEN_123".utf8)
    try writeHistoryBytes(claudeHistoryData, at: claudeHistory)
    try setHistoryModificationDate(t1, at: claudeHistory)

    let fileHistoryDir = root.appendingPathComponent(".claude/file-history", isDirectory: true)
    let fileA = fileHistoryDir.appendingPathComponent("a/file1.bin")
    let fileB = fileHistoryDir.appendingPathComponent("b/file2.bin")
    let fileAData = Data(repeating: 0x41, count: 111)
    let fileBData = Data(repeating: 0x42, count: 222)
    try writeHistoryBytes(fileAData, at: fileA)
    try writeHistoryBytes(fileBData, at: fileB)
    try setHistoryModificationDate(t2, at: fileA)
    try setHistoryModificationDate(t3, at: fileB)
    // 目录自身 mtime 晚于所有普通文件：目录的最近修改应取普通文件最新 mtime。
    try setHistoryModificationDate(laterDirectoryDate, at: fileHistoryDir)

    let codexHistory = root.appendingPathComponent(".codex/history.jsonl")
    try writeHistoryBytes(Data(repeating: 0x43, count: 5), at: codexHistory)
    try setHistoryModificationDate(t4, at: codexHistory)

    let transcription = root.appendingPathComponent(".codex/transcription-history.jsonl")
    try writeHistoryBytes(Data(repeating: 0x44, count: 7), at: transcription)
    try setHistoryModificationDate(t5, at: transcription)

    let archivedDir = root.appendingPathComponent(".codex/archived_sessions", isDirectory: true)
    let archivedFile = archivedDir.appendingPathComponent("old.jsonl")
    try writeHistoryBytes(Data(repeating: 0x45, count: 50), at: archivedFile)
    try setHistoryModificationDate(t6, at: archivedFile)
    try setHistoryModificationDate(laterDirectoryDate, at: archivedDir)

    let report = AIHistoryArchiveAudit.scan(root: root)

    #expect(report.checked == 5)
    #expect(report.incomplete.isEmpty)
    #expect(report.archives.map(\.id) == [
        ".claude/history.jsonl",
        ".claude/file-history",
        ".codex/history.jsonl",
        ".codex/transcription-history.jsonl",
        ".codex/archived_sessions"
    ])
    #expect(report.archives.allSatisfy { $0.id == $0.path })

    let first = report.archives[0]
    #expect(first.tool == "Claude Code")
    #expect(first.label == "Claude Code 输入历史")
    #expect(!first.isDirectory)
    #expect(first.logicalBytes == UInt64(claudeHistoryData.count))
    #expect(!first.isPartial)
    #expect(first.lastModified == t1)

    let second = report.archives[1]
    #expect(second.tool == "Claude Code")
    #expect(second.label == "Claude Code 文件历史版本")
    #expect(second.isDirectory)
    #expect(second.logicalBytes == 111 + 222)
    #expect(!second.isPartial)
    #expect(second.lastModified == t3)

    let third = report.archives[2]
    #expect(third.tool == "Codex")
    #expect(third.label == "Codex 历史记录")
    #expect(third.logicalBytes == 5)
    #expect(!third.isPartial)
    #expect(third.lastModified == t4)

    let fourth = report.archives[3]
    #expect(fourth.tool == "Codex")
    #expect(fourth.label == "Codex 转录历史")
    #expect(fourth.logicalBytes == 7)
    #expect(fourth.lastModified == t5)

    let fifth = report.archives[4]
    #expect(fifth.tool == "Codex")
    #expect(fifth.label == "Codex 归档会话")
    #expect(fifth.isDirectory)
    #expect(fifth.logicalBytes == 50)
    #expect(!fifth.isPartial)
    #expect(fifth.lastModified == t6)

    // 模型字段固定：不含正文、绝对路径或额外信息。
    let fields = Mirror(reflecting: first).children.compactMap(\.label).sorted()
    #expect(fields == [
        "id", "isDirectory", "isPartial", "label", "lastModified", "logicalBytes", "path", "tool"
    ])
    let described = String(describing: report)
    #expect(!described.contains("SECRET"))
    #expect(!described.contains(root.path))

    // 只读：内容与修改时间保持不变。
    #expect(try Data(contentsOf: claudeHistory) == claudeHistoryData)
    #expect(try Data(contentsOf: fileA) == fileAData)
    #expect(try Data(contentsOf: fileB) == fileBData)
    #expect(try historyModificationDate(of: claudeHistory) == t1)
    #expect(try historyModificationDate(of: fileA) == t2)
    #expect(try historyModificationDate(of: fileB) == t3)
    #expect(try historyModificationDate(of: archivedFile) == t6)
    #expect(try historyModificationDate(of: fileHistoryDir) == laterDirectoryDate)
    #expect(try historyModificationDate(of: archivedDir) == laterDirectoryDate)
}

@Test func historyArchiveSkipsSymlinksAndSpecialFilesWithoutFollowing() throws {
    let fm = FileManager.default
    let root = try makeHistoryTempRoot("links")
    let outside = try makeHistoryTempRoot("outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }

    let tKeep = Date(timeIntervalSince1970: 1_701_000_000)

    let outsideFile = outside.appendingPathComponent("secret.txt")
    let outsideFileData = Data("SECRET_OUTSIDE_DATA".utf8)
    try writeHistoryBytes(outsideFileData, at: outsideFile)
    let outsideDir = outside.appendingPathComponent("external", isDirectory: true)
    let outsideBig = outsideDir.appendingPathComponent("big.bin")
    let outsideBigData = Data(repeating: 0x55, count: 4096)
    try writeHistoryBytes(outsideBigData, at: outsideBig)

    let claudeDir = root.appendingPathComponent(".claude", isDirectory: true)
    try fm.createDirectory(at: claudeDir, withIntermediateDirectories: true)
    let historyLink = claudeDir.appendingPathComponent("history.jsonl")
    try fm.createSymbolicLink(at: historyLink, withDestinationURL: outsideFile)
    let fileHistoryLink = claudeDir.appendingPathComponent("file-history")
    try fm.createSymbolicLink(at: fileHistoryLink, withDestinationURL: outsideDir)

    let codexHistory = root.appendingPathComponent(".codex/history.jsonl")
    try writeHistoryBytes(Data(repeating: 0x46, count: 12), at: codexHistory)
    let transcriptionFIFO = root.appendingPathComponent(".codex/transcription-history.jsonl")
    try makeHistoryFIFO(at: transcriptionFIFO)

    let archivedDir = root.appendingPathComponent(".codex/archived_sessions", isDirectory: true)
    let keepFile = archivedDir.appendingPathComponent("keep.jsonl")
    try writeHistoryBytes(Data(repeating: 0x47, count: 30), at: keepFile)
    try setHistoryModificationDate(tKeep, at: keepFile)
    let nestedFileLink = archivedDir.appendingPathComponent("link-file")
    try fm.createSymbolicLink(at: nestedFileLink, withDestinationURL: outsideFile)
    let nestedDirLink = archivedDir.appendingPathComponent("link-dir")
    try fm.createSymbolicLink(at: nestedDirLink, withDestinationURL: outsideDir)
    let nestedFIFO = archivedDir.appendingPathComponent("pipe")
    try makeHistoryFIFO(at: nestedFIFO)

    let report = AIHistoryArchiveAudit.scan(root: root)

    #expect(report.checked == 5)
    // 符号链接视为不完整；固定路径符号链接与特殊文件不进入结果。
    #expect(report.archives.map(\.id) == [".codex/history.jsonl", ".codex/archived_sessions"])
    #expect(report.incomplete.contains(where: { $0.contains(".claude/history.jsonl") && $0.contains("符号链接") }))
    #expect(report.incomplete.contains(where: { $0.contains(".claude/file-history") && $0.contains("符号链接") }))
    #expect(report.incomplete.contains(where: { $0.contains(".codex/transcription-history.jsonl") && $0.contains("特殊文件") }))
    #expect(report.incomplete.contains(where: { $0.contains("link-file") && $0.contains("符号链接") }))
    #expect(report.incomplete.contains(where: { $0.contains("link-dir") && $0.contains("符号链接") }))
    #expect(report.incomplete.contains(where: { $0.contains("pipe") && $0.contains("特殊文件") }))

    let codexRow = report.archives[0]
    #expect(codexRow.logicalBytes == 12)
    #expect(!codexRow.isPartial)

    let archivedRow = report.archives[1]
    #expect(archivedRow.logicalBytes == 30)
    #expect(archivedRow.isPartial)
    #expect(archivedRow.lastModified == tKeep)

    // 链接目标与外部内容保持原样，符号链接未被替换。
    #expect(try Data(contentsOf: outsideFile) == outsideFileData)
    #expect(try Data(contentsOf: outsideBig) == outsideBigData)
    #expect(try fm.destinationOfSymbolicLink(atPath: historyLink.path) == outsideFile.path)
    #expect(try fm.destinationOfSymbolicLink(atPath: fileHistoryLink.path) == outsideDir.path)
    let described = String(describing: report)
    #expect(!described.contains("SECRET"))
    #expect(!described.contains(root.path))
    #expect(!described.contains(outside.path))
}

@Test func historyArchiveEmptyDirectoryFallsBackToDirectoryModificationTime() throws {
    let fm = FileManager.default
    let root = try makeHistoryTempRoot("empty-dir")
    defer { try? fm.removeItem(at: root) }

    let emptyDate = Date(timeIntervalSince1970: 1_700_700_000)
    let fileHistoryDir = root.appendingPathComponent(".claude/file-history", isDirectory: true)
    try fm.createDirectory(at: fileHistoryDir, withIntermediateDirectories: true)
    try setHistoryModificationDate(emptyDate, at: fileHistoryDir)

    let report = AIHistoryArchiveAudit.scan(root: root)

    #expect(report.checked == 5)
    #expect(report.incomplete.isEmpty)
    #expect(report.archives.count == 1)
    let archive = report.archives[0]
    #expect(archive.id == ".claude/file-history")
    #expect(archive.isDirectory)
    #expect(archive.logicalBytes == 0)
    #expect(!archive.isPartial)
    #expect(archive.lastModified == emptyDate)
}

@Test func historyArchiveMarksUnreadableNestedDirectoryPartial() throws {
    let fm = FileManager.default
    let root = try makeHistoryTempRoot("unreadable")
    let locked = root.appendingPathComponent(".claude/file-history/locked", isDirectory: true)
    defer {
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
        try? fm.removeItem(at: root)
    }

    let t1 = Date(timeIntervalSince1970: 1_702_000_000)
    let topFile = root.appendingPathComponent(".claude/file-history/top.bin")
    try writeHistoryBytes(Data(repeating: 0x31, count: 10), at: topFile)
    try setHistoryModificationDate(t1, at: topFile)
    try fm.createDirectory(at: locked, withIntermediateDirectories: false)
    try Data(repeating: 0x32, count: 99).write(to: locked.appendingPathComponent("hidden.bin"))
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)

    let report = AIHistoryArchiveAudit.scan(root: root)

    #expect(report.checked == 5)
    #expect(report.archives.count == 1)
    let archive = report.archives[0]
    #expect(archive.id == ".claude/file-history")
    #expect(archive.isDirectory)
    #expect(archive.logicalBytes == 10)
    #expect(archive.isPartial)
    #expect(archive.lastModified == t1)
    #expect(report.incomplete.contains(where: { $0.contains(".claude/file-history/locked") }))
    #expect(!String(describing: report).contains(root.path))
}

@Test func historyArchiveMarksDepthLimitPartial() throws {
    let fm = FileManager.default
    let root = try makeHistoryTempRoot("depth")
    defer { try? fm.removeItem(at: root) }

    let t1 = Date(timeIntervalSince1970: 1_703_000_000)
    let fileHistoryDir = root.appendingPathComponent(".claude/file-history", isDirectory: true)
    let topFile = fileHistoryDir.appendingPathComponent("top.bin")
    try writeHistoryBytes(Data(repeating: 0x51, count: 10), at: topFile)
    try setHistoryModificationDate(t1, at: topFile)

    var deepest = fileHistoryDir
    for index in 1...33 {
        deepest = deepest.appendingPathComponent("d\(index)", isDirectory: true)
    }
    let deepFile = deepest.appendingPathComponent("deep.bin")
    try writeHistoryBytes(Data(repeating: 0x52, count: 99), at: deepFile)

    let report = AIHistoryArchiveAudit.scan(root: root)

    #expect(report.checked == 5)
    #expect(report.archives.count == 1)
    let archive = report.archives[0]
    #expect(archive.id == ".claude/file-history")
    #expect(archive.isPartial)
    #expect(archive.logicalBytes == 10)
    #expect(archive.lastModified == t1)
    #expect(report.incomplete.contains(where: { $0.contains("深度上限") }))
    #expect(!String(describing: report).contains(root.path))
}

@Test func historyArchiveHonorsEntryLimitAndDeadline() throws {
    let fm = FileManager.default
    let root = try makeHistoryTempRoot("limits")
    defer { try? fm.removeItem(at: root) }

    try writeHistoryBytes(Data(repeating: 0x61, count: 10), at: root.appendingPathComponent(".claude/history.jsonl"))
    let fileHistoryDir = root.appendingPathComponent(".claude/file-history", isDirectory: true)
    for index in 0..<3 {
        try writeHistoryBytes(
            Data(repeating: 0x62, count: 10),
            at: fileHistoryDir.appendingPathComponent("f\(index).bin")
        )
    }
    try writeHistoryBytes(Data(repeating: 0x63, count: 4), at: root.appendingPathComponent(".codex/history.jsonl"))

    let limited = AIHistoryArchiveAudit.scan(root: root, entryLimit: 2)
    #expect(limited.checked == 5)
    #expect(limited.archives.map(\.id) == [".claude/history.jsonl", ".claude/file-history", ".codex/history.jsonl"])
    let limitedDir = limited.archives[1]
    #expect(limitedDir.isPartial)
    // 前 2 个条目各 10 字节：保留已测下界，不把剩余条目计入。
    #expect(limitedDir.logicalBytes == 20)
    #expect(limited.incomplete.contains(where: { $0.contains("条目上限") }))
    #expect(limited.archives[0].logicalBytes == 10)
    #expect(limited.archives[2].logicalBytes == 4)

    let zeroLimit = AIHistoryArchiveAudit.scan(root: root, entryLimit: 0)
    #expect(zeroLimit.checked == 5)
    let zeroDir = try #require(zeroLimit.archives.first { $0.id == ".claude/file-history" })
    #expect(zeroDir.isPartial)
    #expect(zeroDir.logicalBytes == 0)
    #expect(zeroLimit.incomplete.contains(where: { $0.contains("条目上限") }))
    #expect(zeroLimit.archives.first { $0.id == ".claude/history.jsonl" }?.logicalBytes == 10)
    #expect(zeroLimit.archives.first { $0.id == ".codex/history.jsonl" }?.logicalBytes == 4)

    let expired = AIHistoryArchiveAudit.scan(root: root, deadlineSeconds: 0)
    #expect(expired.checked == 0)
    #expect(expired.archives.isEmpty)
    #expect(expired.incomplete.count == 1)
    #expect(expired.incomplete[0].contains("时间预算"))
}

@Test func historyArchiveHandlesMissingAndNonDirectoryRoots() throws {
    let fm = FileManager.default
    let root = try makeHistoryTempRoot("roots")
    defer { try? fm.removeItem(at: root) }

    let missingRoot = root.appendingPathComponent("missing", isDirectory: true)
    let missing = AIHistoryArchiveAudit.scan(root: missingRoot)
    #expect(missing.archives.isEmpty)
    #expect(missing.checked == 0)
    #expect(missing.incomplete.isEmpty)

    let fileRoot = root.appendingPathComponent("plain-file")
    try Data([1, 2, 3]).write(to: fileRoot)
    let fileReport = AIHistoryArchiveAudit.scan(root: fileRoot)
    #expect(fileReport.archives.isEmpty)
    #expect(fileReport.checked == 0)
    #expect(fileReport.incomplete.isEmpty)

    let emptyRoot = root.appendingPathComponent("empty", isDirectory: true)
    try fm.createDirectory(at: emptyRoot, withIntermediateDirectories: false)
    let empty = AIHistoryArchiveAudit.scan(root: emptyRoot)
    #expect(empty.archives.isEmpty)
    #expect(empty.checked == 5)
    #expect(empty.incomplete.isEmpty)

    let targetRoot = root.appendingPathComponent("target", isDirectory: true)
    try writeHistoryBytes(Data([7]), at: targetRoot.appendingPathComponent(".claude/history.jsonl"))
    let symlinkRoot = root.appendingPathComponent("linked-root", isDirectory: true)
    try fm.createSymbolicLink(at: symlinkRoot, withDestinationURL: targetRoot)
    let linked = AIHistoryArchiveAudit.scan(root: symlinkRoot)
    #expect(linked.archives.isEmpty)
    #expect(linked.checked == 0)
    #expect(linked.incomplete.contains(where: { $0.contains("符号链接") }))

    let invalid = AIHistoryArchiveAudit.scan(root: URL(string: "https://example.com")!)
    #expect(invalid.archives.isEmpty)
    #expect(invalid.checked == 0)
    #expect(!invalid.incomplete.isEmpty)
}
