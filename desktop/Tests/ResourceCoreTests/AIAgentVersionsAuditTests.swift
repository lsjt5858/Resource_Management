import Foundation
import Testing
@testable import ResourceCore

private let claudeVersions = ".local/share/claude/versions"
private let claudeActive = ".local/bin/claude"

private func makeVersionsRoot(_ label: String) throws -> URL {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

private func writeFixture(_ byte: UInt8, count: Int, to url: URL) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try Data(repeating: byte, count: count).write(to: url)
}

private func setModification(_ date: Date, at url: URL) throws {
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
}

@Test func aiVersionsVerifiedActiveMarksOldCandidatesAndMeasuresSizes() throws {
    let fm = FileManager.default
    let root = try makeVersionsRoot("ai-versions-verified")
    defer { try? fm.removeItem(at: root) }

    let versions = root.appendingPathComponent(claudeVersions, isDirectory: true)
    let v1 = versions.appendingPathComponent("1.9.0", isDirectory: true)
    let v2 = versions.appendingPathComponent("2.0.0", isDirectory: true)
    let v3 = versions.appendingPathComponent("2.1.0", isDirectory: true)
    try writeFixture(1, count: 10, to: v1.appendingPathComponent("claude"))
    try writeFixture(2, count: 100, to: v2.appendingPathComponent("claude"))
    try writeFixture(3, count: 50, to: v2.appendingPathComponent("lib/helper.bin"))
    try writeFixture(4, count: 200, to: v3.appendingPathComponent("claude"))

    try setModification(Date(timeIntervalSince1970: 1_672_531_200), at: v1)
    try setModification(Date(timeIntervalSince1970: 1_704_067_200), at: v2)
    try setModification(Date(timeIntervalSince1970: 1_735_689_600), at: v3)

    let active = root.appendingPathComponent(claudeActive)
    try fm.createDirectory(at: active.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.createSymbolicLink(
        atPath: active.path,
        withDestinationPath: "../../.local/share/claude/versions/2.0.0/claude"
    )

    let report = AIAgentVersionsAudit.audit(root: root, keepPrevious: 1)
    #expect(report.tools.map(\.id) == ["claude"])
    let tool = try #require(report.tools.first)
    #expect(tool.tool == "Claude Code")
    #expect(tool.versionsRoot == claudeVersions)
    #expect(tool.activeState == .verified)
    #expect(tool.activeVersion == "2.0.0")
    #expect(tool.activeReason == nil)
    #expect(tool.incomplete.isEmpty)
    #expect(tool.entries.map(\.name) == ["2.1.0", "2.0.0", "1.9.0"])
    #expect(tool.entries.allSatisfy { $0.lastModified != nil })

    let newest = tool.entries[0]
    let activeEntry = tool.entries[1]
    let old = tool.entries[2]
    #expect(newest.isKeptNewest && !newest.isActive && !newest.isOldCandidate)
    #expect(activeEntry.isActive && !activeEntry.isKeptNewest && !activeEntry.isOldCandidate)
    #expect(old.isOldCandidate && !old.isActive && !old.isKeptNewest)
    #expect(newest.logicalBytes == 200)
    #expect(activeEntry.logicalBytes == 150)
    #expect(old.logicalBytes == 10)

    let keepTwo = try #require(AIAgentVersionsAudit.audit(root: root, keepPrevious: 2).tools.first)
    #expect(keepTwo.entries.map(\.isKeptNewest) == [true, true, false])
    #expect(keepTwo.entries.map(\.isOldCandidate) == [false, false, true])
    #expect(keepTwo.entries.map(\.isActive) == [false, true, false])

    let keepZero = try #require(AIAgentVersionsAudit.audit(root: root, keepPrevious: 0).tools.first)
    #expect(keepZero.entries.map(\.isKeptNewest) == [false, false, false])
    #expect(keepZero.entries.map(\.isOldCandidate) == [true, false, true])

    #expect(try Data(contentsOf: v2.appendingPathComponent("claude")) == Data(repeating: 2, count: 100))
}

@Test func aiVersionsUnresolvedActiveStatesNeverMarkOldCandidates() throws {
    let fm = FileManager.default
    let root = try makeVersionsRoot("ai-versions-states")
    defer { try? fm.removeItem(at: root) }
    let now = Date(timeIntervalSince1970: 1_760_000_000)

    // Claude Code: version root exists, active symlink is missing.
    let claude = root.appendingPathComponent(claudeVersions, isDirectory: true)
    for (name, daysAgo) in [("2.0.0", 20.0), ("1.0.0", 60.0)] {
        let dir = claude.appendingPathComponent(name, isDirectory: true)
        try writeFixture(5, count: 10, to: dir.appendingPathComponent("claude"))
        try setModification(now.addingTimeInterval(-daysAgo * 86_400), at: dir)
    }

    // Cursor Agent: active path exists but is a regular file, not a symlink.
    let cursor = root.appendingPathComponent(".local/share/cursor-agent/versions", isDirectory: true)
    for (name, daysAgo) in [("0.48.7", 2.0), ("0.47.2", 30.0)] {
        let dir = cursor.appendingPathComponent(name, isDirectory: true)
        try writeFixture(5, count: 20, to: dir.appendingPathComponent("cursor-agent"))
        try setModification(now.addingTimeInterval(-daysAgo * 86_400), at: dir)
    }
    let cursorActive = root.appendingPathComponent(".local/bin/cursor-agent")
    try writeFixture(7, count: 4, to: cursorActive)

    // Cursor Agent (desktop worker): active symlink escapes the version root.
    let workerBase = root.appendingPathComponent(
        "Library/Application Support/Cursor/User/globalStorage/anysphere.cursor-agent-worker/agent-cli",
        isDirectory: true
    )
    let workerVersions = workerBase.appendingPathComponent(
        ".local/share/cursor-agent/versions",
        isDirectory: true
    )
    let workerVersion = workerVersions.appendingPathComponent("0.48.1", isDirectory: true)
    try writeFixture(8, count: 30, to: workerVersion.appendingPathComponent("cursor-agent"))
    try setModification(now, at: workerVersion)
    let outsideBinary = root.appendingPathComponent("outside/cursor-agent/cursor-agent")
    try writeFixture(9, count: 50, to: outsideBinary)
    let workerActive = workerBase.appendingPathComponent(".local/bin/cursor-agent")
    try fm.createDirectory(at: workerActive.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.createSymbolicLink(atPath: workerActive.path, withDestinationPath: outsideBinary.path)

    // GitHub Copilot CLI: symlink points inside versions root but the target is missing.
    let copilot = root.appendingPathComponent(".copilot/pkg/universal", isDirectory: true)
    let copilotVersion = copilot.appendingPathComponent("1.0.0", isDirectory: true)
    try writeFixture(6, count: 15, to: copilotVersion.appendingPathComponent("copilot"))
    try setModification(now, at: copilotVersion)
    let copilotActive = root.appendingPathComponent(".local/bin/copilot")
    try fm.createSymbolicLink(
        atPath: copilotActive.path,
        withDestinationPath: "../../.copilot/pkg/universal/9.9.9/copilot"
    )

    let report = AIAgentVersionsAudit.audit(root: root, keepPrevious: 0)
    #expect(report.tools.map(\.id) == ["claude", "cursor-agent", "cursor-agent-worker", "copilot"])
    let byID = Dictionary(uniqueKeysWithValues: report.tools.map { ($0.id, $0) })
    #expect(byID["claude"]?.activeState == .activeLinkMissing)
    #expect(byID["cursor-agent"]?.activeState == .activeLinkMissing)
    #expect(byID["cursor-agent-worker"]?.activeState == .unresolved)
    #expect(byID["copilot"]?.activeState == .unresolved)
    #expect(report.tools.allSatisfy { $0.activeVersion == nil && $0.activeReason != nil })
    #expect(report.tools.allSatisfy { tool in
        tool.entries.allSatisfy { !$0.isActive && !$0.isOldCandidate }
    })
    #expect(byID["claude"]?.entries.count == 2)
    #expect(byID["cursor-agent"]?.entries.count == 2)
    #expect(byID["cursor-agent-worker"]?.entries.map(\.name) == ["0.48.1"])
    #expect(byID["copilot"]?.entries.map(\.name) == ["1.0.0"])
}

@Test func aiVersionsMissingOrSymlinkedRootsAreOmittedAndNeverFollowed() throws {
    let fm = FileManager.default
    let root = try makeVersionsRoot("ai-versions-roots")
    defer { try? fm.removeItem(at: root) }

    let outside = root.appendingPathComponent("outside-versions", isDirectory: true)
    let outsideVersion = outside.appendingPathComponent("9.9.9", isDirectory: true)
    try writeFixture(1, count: 42, to: outsideVersion.appendingPathComponent("claude"))

    // Claude: version root is missing; active link points at outside fixture.
    let claudeBin = root.appendingPathComponent(".local/bin", isDirectory: true)
    try fm.createDirectory(at: claudeBin, withIntermediateDirectories: true)
    try fm.createSymbolicLink(
        atPath: claudeBin.appendingPathComponent("claude").path,
        withDestinationPath: outsideVersion.appendingPathComponent("claude").path
    )

    // Cursor Agent: versions directory itself is a symlink.
    let cursorBase = root.appendingPathComponent(".local/share/cursor-agent", isDirectory: true)
    try fm.createDirectory(at: cursorBase, withIntermediateDirectories: true)
    try fm.createSymbolicLink(
        atPath: cursorBase.appendingPathComponent("versions").path,
        withDestinationPath: outside.path
    )

    // Copilot: version root is a regular file, not a directory.
    let copilotBase = root.appendingPathComponent(".copilot/pkg", isDirectory: true)
    try fm.createDirectory(at: copilotBase, withIntermediateDirectories: true)
    try Data([1]).write(to: copilotBase.appendingPathComponent("universal"))

    let report = AIAgentVersionsAudit.audit(root: root)
    #expect(report.tools.isEmpty)
    #expect(try Data(contentsOf: outsideVersion.appendingPathComponent("claude"))
        == Data(repeating: 1, count: 42))

    let absent = root.appendingPathComponent("absent-root", isDirectory: true)
    #expect(AIAgentVersionsAudit.audit(root: absent).tools.isEmpty)
}

@Test func aiVersionsSkipsSymlinkEntriesAndMarksNestedLinksIncomplete() throws {
    let fm = FileManager.default
    let root = try makeVersionsRoot("ai-versions-links")
    defer { try? fm.removeItem(at: root) }

    let versions = root.appendingPathComponent(claudeVersions, isDirectory: true)
    let outside = root.appendingPathComponent("outside", isDirectory: true)
    try writeFixture(9, count: 5000, to: outside.appendingPathComponent("payload"))
    let same = Date(timeIntervalSince1970: 1_700_000_000)

    let a = versions.appendingPathComponent("a", isDirectory: true)
    try writeFixture(2, count: 10, to: a.appendingPathComponent("claude"))
    try writeFixture(3, count: 5, to: a.appendingPathComponent("nested/extra.bin"))
    try setModification(same, at: a)

    let b = versions.appendingPathComponent("b", isDirectory: true)
    try writeFixture(4, count: 20, to: b.appendingPathComponent("claude"))
    try fm.createSymbolicLink(at: b.appendingPathComponent("escape"), withDestinationURL: outside)
    try setModification(same, at: b)

    let d = versions.appendingPathComponent("d")
    try writeFixture(5, count: 7, to: d)
    try setModification(Date(timeIntervalSince1970: 1_600_000_000), at: d)

    try fm.createSymbolicLink(at: versions.appendingPathComponent("link-version"), withDestinationURL: outside)

    let active = root.appendingPathComponent(claudeActive)
    try fm.createDirectory(at: active.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.createSymbolicLink(
        atPath: active.path,
        withDestinationPath: "../../.local/share/claude/versions/a/claude"
    )

    let report = AIAgentVersionsAudit.audit(root: root, keepPrevious: 1)
    let tool = try #require(report.tools.first)
    #expect(tool.activeState == .verified)
    #expect(tool.activeVersion == "a")
    #expect(tool.entries.map(\.name) == ["a", "b", "d"])

    let entryA = tool.entries[0]
    let entryB = tool.entries[1]
    let entryD = tool.entries[2]
    #expect(entryA.logicalBytes == 15)
    #expect(entryA.isActive && entryA.isKeptNewest && !entryA.isOldCandidate)
    #expect(entryB.logicalBytes == nil)
    #expect(!entryB.isActive && !entryB.isKeptNewest && entryB.isOldCandidate)
    #expect(entryD.logicalBytes == 7)
    #expect(!entryD.isKeptNewest && entryD.isOldCandidate)

    #expect(!tool.entries.contains { $0.name == "link-version" })
    #expect(tool.incomplete.contains { $0.contains("link-version") })
    #expect(tool.incomplete.contains { $0.hasPrefix("b：") && $0.contains("符号链接") })
    #expect(try Data(contentsOf: outside.appendingPathComponent("payload")).count == 5000)
    #expect(AIAgentVersionsAudit.audit(root: root, keepPrevious: 1) == report)
}

@Test func aiVersionsAbsoluteLinkBoundariesAndRelativeEscape() throws {
    let fm = FileManager.default
    let root = try makeVersionsRoot("ai-versions-absolute")
    defer { try? fm.removeItem(at: root) }

    let versions = root.appendingPathComponent(claudeVersions, isDirectory: true)
    let older = versions.appendingPathComponent("1.0.0", isDirectory: true)
    let newer = versions.appendingPathComponent("2.0.0", isDirectory: true)
    try writeFixture(1, count: 12, to: older.appendingPathComponent("claude"))
    try writeFixture(2, count: 24, to: newer.appendingPathComponent("claude"))
    try setModification(Date(timeIntervalSince1970: 1_700_000_000), at: older)
    try setModification(Date(timeIntervalSince1970: 1_750_000_000), at: newer)

    let active = root.appendingPathComponent(claudeActive)
    try fm.createDirectory(at: active.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.createSymbolicLink(
        atPath: active.path,
        withDestinationPath: newer.appendingPathComponent("claude").path
    )

    let report = AIAgentVersionsAudit.audit(root: root, keepPrevious: -3)
    let tool = try #require(report.tools.first)
    #expect(tool.activeState == .verified)
    #expect(tool.activeVersion == "2.0.0")
    #expect(tool.entries.map(\.name) == ["2.0.0", "1.0.0"])
    #expect(tool.entries.map(\.isKeptNewest) == [false, false])
    #expect(tool.entries.map(\.isActive) == [true, false])
    #expect(tool.entries.map(\.isOldCandidate) == [false, true])
    #expect(tool.incomplete.isEmpty)

    let emptyRoot = try makeVersionsRoot("ai-versions-empty")
    defer { try? fm.removeItem(at: emptyRoot) }
    try fm.createDirectory(
        at: emptyRoot.appendingPathComponent(claudeVersions, isDirectory: true),
        withIntermediateDirectories: true
    )
    let emptyTool = try #require(AIAgentVersionsAudit.audit(root: emptyRoot).tools.first)
    #expect(emptyTool.entries.isEmpty)
    #expect(emptyTool.activeState == .activeLinkMissing)
    #expect(emptyTool.activeVersion == nil)
    #expect(emptyTool.activeReason != nil)

    let escapingActive = emptyRoot.appendingPathComponent(claudeActive)
    try fm.createDirectory(at: escapingActive.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.createSymbolicLink(atPath: escapingActive.path, withDestinationPath: "../../../outside/claude")
    let escapedTool = try #require(AIAgentVersionsAudit.audit(root: emptyRoot).tools.first)
    #expect(escapedTool.activeState == .unresolved)
    #expect(escapedTool.activeVersion == nil)
    #expect(escapedTool.activeReason != nil)
}
