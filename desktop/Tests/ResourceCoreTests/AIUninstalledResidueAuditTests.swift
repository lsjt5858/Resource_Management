import Darwin
import Foundation
import Testing
@testable import ResourceCore

// F133 · 已卸载工具残留只读候选检查。所有夹具位于临时目录；测试显式注入临时
// applicationDirs / binaryDirs，不访问真实 HOME、/Applications 或系统 bin，
// 不执行任何程序，也不删除任何非夹具文件。

private struct ResidueFixtureError: Error {}

private func makeResidueTempDir(_ label: String) throws -> URL {
    let fm = FileManager.default
    let url = fm.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("ai-residue-\(label)-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: url, withIntermediateDirectories: false)
    return url
}

private func writeResidueBytes(_ data: Data, at url: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
}

private func setResidueModificationDate(_ date: Date, at url: URL) throws {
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
    guard result == 0 else { throw ResidueFixtureError() }
}

private func makeResidueFIFO(at url: URL) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    let result = url.path.withCString { mkfifo($0, 0o600) }
    guard result == 0 else { throw ResidueFixtureError() }
}

private struct ResidueFixture {
    let base: URL
    let home: URL
    let apps: URL
    let bins: URL

    init(_ label: String) throws {
        let fm = FileManager.default
        base = try makeResidueTempDir(label)
        home = base.appendingPathComponent("home", isDirectory: true)
        apps = base.appendingPathComponent("apps", isDirectory: true)
        bins = base.appendingPathComponent("bins", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        try fm.createDirectory(at: apps, withIntermediateDirectories: true)
        try fm.createDirectory(at: bins, withIntermediateDirectories: true)
    }

    func scan(applicationDirs: [URL]? = nil, binaryDirs: [URL]? = nil,
              deadlineSeconds: Double = 4, entryLimit: Int = 20000) -> AIUninstalledResidueAudit.Report {
        AIUninstalledResidueAudit.scan(
            home: home,
            applicationDirs: applicationDirs ?? [apps],
            binaryDirs: binaryDirs ?? [bins],
            deadlineSeconds: deadlineSeconds,
            entryLimit: entryLimit
        )
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: base)
    }
}

@Test func uninstalledResidueListsExistingDataWithoutEvidenceInStableOrder() throws {
    let fm = FileManager.default
    let fx = try ResidueFixture("order")
    defer { fx.cleanup() }

    let t1 = Date(timeIntervalSince1970: 1_710_000_000)
    let t2 = Date(timeIntervalSince1970: 1_710_100_000)
    let t3 = Date(timeIntervalSince1970: 1_710_200_000)
    let t4 = Date(timeIntervalSince1970: 1_710_300_000)
    let t5 = Date(timeIntervalSince1970: 1_710_400_000)
    let t6 = Date(timeIntervalSince1970: 1_710_500_000)

    let claudeFile = fx.home.appendingPathComponent(".claude/history.jsonl")
    let claudeData = Data("SECRET_CLAUDE_DATA_123".utf8)
    try writeResidueBytes(claudeData, at: claudeFile)
    try setResidueModificationDate(t1, at: claudeFile)

    let desktopFile = fx.home.appendingPathComponent("Library/Application Support/Claude/db/big.bin")
    try writeResidueBytes(Data(repeating: 0x21, count: 200), at: desktopFile)
    try setResidueModificationDate(t2, at: desktopFile)

    let cursorSupportFile = fx.home.appendingPathComponent("Library/Application Support/Cursor/state.bin")
    try writeResidueBytes(Data(repeating: 0x22, count: 50), at: cursorSupportFile)
    try setResidueModificationDate(t3, at: cursorSupportFile)

    let cursorDotFile = fx.home.appendingPathComponent(".cursor/config.json")
    try writeResidueBytes(Data(repeating: 0x23, count: 70), at: cursorDotFile)
    try setResidueModificationDate(t4, at: cursorDotFile)

    let openCodeFile = fx.home.appendingPathComponent(".config/opencode/data.bin")
    try writeResidueBytes(Data(repeating: 0x24, count: 30), at: openCodeFile)
    try setResidueModificationDate(t5, at: openCodeFile)

    let ollamaFile = fx.home.appendingPathComponent(".ollama/model.bin")
    try writeResidueBytes(Data(repeating: 0x25, count: 40), at: ollamaFile)
    try setResidueModificationDate(t6, at: ollamaFile)

    let report = fx.scan()

    #expect(report.checkedTools == 6)
    #expect(report.incomplete.isEmpty)
    #expect(report.residues.map(\.id) == [
        "claude-code|.claude",
        "claude-desktop|Library/Application Support/Claude",
        "cursor|Library/Application Support/Cursor",
        "cursor|.cursor",
        "opencode|.config/opencode",
        "ollama|.ollama"
    ])
    #expect(Set(report.residues.map(\.id)).count == report.residues.count)

    let claude = report.residues[0]
    #expect(claude.tool == "Claude Code")
    #expect(claude.dataPath == ".claude")
    #expect(claude.logicalBytes == UInt64(claudeData.count))
    #expect(!claude.isPartial)
    #expect(claude.lastModified == t1)

    let desktop = report.residues[1]
    #expect(desktop.tool == "Claude Desktop")
    #expect(desktop.dataPath == "Library/Application Support/Claude")
    #expect(desktop.logicalBytes == 200)
    #expect(desktop.lastModified == t2)

    let cursorSupport = report.residues[2]
    #expect(cursorSupport.tool == "Cursor")
    #expect(cursorSupport.dataPath == "Library/Application Support/Cursor")
    #expect(cursorSupport.logicalBytes == 50)
    #expect(cursorSupport.lastModified == t3)

    let cursorDot = report.residues[3]
    #expect(cursorDot.tool == "Cursor")
    #expect(cursorDot.dataPath == ".cursor")
    #expect(cursorDot.logicalBytes == 70)
    #expect(cursorDot.lastModified == t4)

    let openCode = report.residues[4]
    #expect(openCode.tool == "OpenCode")
    #expect(openCode.logicalBytes == 30)
    #expect(openCode.lastModified == t5)

    let ollama = report.residues[5]
    #expect(ollama.tool == "Ollama")
    #expect(ollama.logicalBytes == 40)
    #expect(ollama.lastModified == t6)

    // 模型字段固定；不含正文、绝对宿主路径或外部信息。
    let fields = Mirror(reflecting: claude).children.compactMap(\.label).sorted()
    #expect(fields == ["dataPath", "id", "isPartial", "lastModified", "logicalBytes", "tool"])
    let described = String(describing: report)
    #expect(!described.contains("SECRET"))
    #expect(!described.contains(fx.home.path))
    #expect(!described.contains(fx.base.path))

    // 只读：内容保持不变。
    #expect(try Data(contentsOf: claudeFile) == claudeData)
    #expect(try fm.contentsOfDirectory(atPath: fx.home.appendingPathComponent(".claude").path) == ["history.jsonl"])
}

@Test func uninstalledResidueSuppressesToolsWithAnyInstallEvidence() throws {
    let fm = FileManager.default
    let fx = try ResidueFixture("evidence")
    let appsA = try makeResidueTempDir("evidence-apps-a")
    let appsB = try makeResidueTempDir("evidence-apps-b")
    let binsA = try makeResidueTempDir("evidence-bins-a")
    let binsB = try makeResidueTempDir("evidence-bins-b")
    defer {
        fx.cleanup()
        try? fm.removeItem(at: appsA)
        try? fm.removeItem(at: appsB)
        try? fm.removeItem(at: binsA)
        try? fm.removeItem(at: binsB)
    }

    // 所有工具都有数据路径存在；只有 OpenCode 没有任何安装证据。
    try writeResidueBytes(Data([1]), at: fx.home.appendingPathComponent(".claude/x.bin"))
    try writeResidueBytes(Data([1, 2]), at: fx.home.appendingPathComponent("Library/Application Support/Claude/x.bin"))
    try writeResidueBytes(Data([1, 2, 3]), at: fx.home.appendingPathComponent(".codex/x.bin"))
    try writeResidueBytes(Data([1, 2, 3, 4]), at: fx.home.appendingPathComponent("Library/Application Support/Cursor/x.bin"))
    try writeResidueBytes(Data(repeating: 0x35, count: 5), at: fx.home.appendingPathComponent(".cursor/x.bin"))
    try writeResidueBytes(Data(repeating: 0x36, count: 6), at: fx.home.appendingPathComponent(".config/opencode/x.bin"))
    try writeResidueBytes(Data(repeating: 0x37, count: 7), at: fx.home.appendingPathComponent(".ollama/x.bin"))

    // Claude Code：bin 目录中的符号链接（npm 安装常见形态）指向存在的目标即算证据。
    let realClaude = fx.base.appendingPathComponent("targets/claude-real")
    try writeResidueBytes(Data("binary".utf8), at: realClaude)
    try fm.createSymbolicLink(
        at: binsA.appendingPathComponent("claude"),
        withDestinationURL: realClaude
    )
    // Claude Desktop：app 目录中的 .app 目录即算证据。
    try fm.createDirectory(at: appsB.appendingPathComponent("Claude.app"), withIntermediateDirectories: false)
    // Codex：app 目录证据。
    try fm.createDirectory(at: appsA.appendingPathComponent("Codex.app"), withIntermediateDirectories: false)
    // Cursor：bin 目录中的普通文件即算证据，且不要求可执行位。
    let cursorBinary = binsB.appendingPathComponent("cursor")
    try writeResidueBytes(Data("shim".utf8), at: cursorBinary)
    try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: cursorBinary.path)
    // Ollama：另一个 app 目录证据。
    try fm.createDirectory(at: appsB.appendingPathComponent("Ollama.app"), withIntermediateDirectories: false)

    let report = fx.scan(applicationDirs: [appsA, appsB], binaryDirs: [binsA, binsB])

    #expect(report.checkedTools == 6)
    #expect(report.incomplete.isEmpty)
    #expect(report.residues.map(\.id) == ["opencode|.config/opencode"])
    #expect(report.residues[0].tool == "OpenCode")
    #expect(report.residues[0].logicalBytes == 6)
    #expect(!report.residues[0].isPartial)
}

@Test func uninstalledResidueTreatsBrokenEvidenceSymlinkAsAbsent() throws {
    let fm = FileManager.default
    let fx = try ResidueFixture("broken-evidence")
    defer { fx.cleanup() }

    try writeResidueBytes(Data(repeating: 0x41, count: 8), at: fx.home.appendingPathComponent(".codex/x.bin"))
    try writeResidueBytes(Data(repeating: 0x42, count: 7), at: fx.home.appendingPathComponent(".ollama/x.bin"))
    try writeResidueBytes(Data("ollama-binary".utf8), at: fx.bins.appendingPathComponent("ollama"))
    // 断链证据：目标不存在，stat 返回 ENOENT，视为没有安装证据。
    let brokenTarget = fx.base.appendingPathComponent("missing/codex")
    try fm.createSymbolicLink(
        at: fx.bins.appendingPathComponent("codex"),
        withDestinationURL: brokenTarget
    )

    let report = fx.scan()

    #expect(report.checkedTools == 6)
    #expect(report.incomplete.isEmpty)
    #expect(report.residues.map(\.id) == ["codex|.codex"])
    #expect(report.residues[0].logicalBytes == 8)
}

@Test func uninstalledResidueDoesNotFollowDataSymlinks() throws {
    let fm = FileManager.default
    let fx = try ResidueFixture("data-links")
    let outside = try makeResidueTempDir("data-links-outside")
    defer {
        fx.cleanup()
        try? fm.removeItem(at: outside)
    }

    let outsideFile = outside.appendingPathComponent("payload.bin")
    let outsideData = Data("SECRET_OUTSIDE_PAYLOAD".utf8)
    try writeResidueBytes(outsideData, at: outsideFile)
    let outsideConfig = outside.appendingPathComponent("config/opencode")
    try writeResidueBytes(Data(repeating: 0x61, count: 64), at: outsideConfig.appendingPathComponent("data.bin"))

    try fm.createSymbolicLink(
        at: fx.home.appendingPathComponent(".claude"),
        withDestinationURL: outside
    )
    try fm.createDirectory(
        at: fx.home.appendingPathComponent("Library/Application Support", isDirectory: true),
        withIntermediateDirectories: true
    )
    try fm.createSymbolicLink(
        at: fx.home.appendingPathComponent("Library/Application Support/Claude"),
        withDestinationURL: outsideFile
    )
    try fm.createSymbolicLink(
        at: fx.home.appendingPathComponent(".config"),
        withDestinationURL: outside.appendingPathComponent("config", isDirectory: true)
    )
    try writeResidueBytes(Data(repeating: 0x62, count: 40), at: fx.home.appendingPathComponent(".ollama/x.bin"))

    let report = fx.scan()

    #expect(report.checkedTools == 6)
    #expect(report.residues.map(\.id) == ["ollama|.ollama"])
    #expect(report.incomplete.contains(where: { $0.contains(".claude") && $0.contains("符号链接") }))
    #expect(report.incomplete.contains(where: { $0.contains("Library/Application Support/Claude") && $0.contains("符号链接") }))
    #expect(report.incomplete.contains(where: { $0.contains(".config") && $0.contains("符号链接") }))
    #expect(!report.residues.contains { $0.id.hasPrefix("claude-code|") || $0.id.hasPrefix("claude-desktop|") || $0.id.hasPrefix("opencode|") })

    // 外部内容与数据符号链接保持原样。
    #expect(try Data(contentsOf: outsideFile) == outsideData)
    #expect(try fm.destinationOfSymbolicLink(atPath: fx.home.appendingPathComponent(".claude").path) == outside.path)
    let described = String(describing: report)
    #expect(!described.contains("SECRET"))
    #expect(!described.contains(fx.home.path))
    #expect(!described.contains(outside.path))
}

@Test func uninstalledResidueMeasuresNestedFilesAndSpecialEntriesPartial() throws {
    let fm = FileManager.default
    let fx = try ResidueFixture("measure")
    let outside = try makeResidueTempDir("measure-outside")
    let locked = fx.home.appendingPathComponent(".ollama/locked", isDirectory: true)
    defer {
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
        fx.cleanup()
        try? fm.removeItem(at: outside)
    }

    let t1 = Date(timeIntervalSince1970: 1_711_000_000)
    let t2 = Date(timeIntervalSince1970: 1_711_100_000)
    let t3 = Date(timeIntervalSince1970: 1_711_200_000)
    let t4 = Date(timeIntervalSince1970: 1_711_300_000)
    let laterDirectoryDate = Date(timeIntervalSince1970: 1_711_900_000)

    // 普通文件作为数据路径也算存在。
    let claudeFile = fx.home.appendingPathComponent(".claude")
    let claudeData = Data("SECRET_CLAUDE_REGULAR_FILE_DATA_1234".utf8)
    try writeResidueBytes(claudeData, at: claudeFile)
    try setResidueModificationDate(t3, at: claudeFile)

    // 空目录回退到目录自身 mtime。
    let codexDir = fx.home.appendingPathComponent(".codex", isDirectory: true)
    try fm.createDirectory(at: codexDir, withIntermediateDirectories: true)
    try setResidueModificationDate(t4, at: codexDir)

    // Ollama 目录：嵌套普通文件、符号链接、特殊文件与不可读目录。
    let outsideFile = outside.appendingPathComponent("big.bin")
    let outsideData = Data(repeating: 0x66, count: 5000)
    try writeResidueBytes(outsideData, at: outsideFile)
    let outsideDir = outside.appendingPathComponent("external", isDirectory: true)
    try writeResidueBytes(Data(repeating: 0x67, count: 3000), at: outsideDir.appendingPathComponent("big.bin"))

    let ollamaDir = fx.home.appendingPathComponent(".ollama", isDirectory: true)
    try writeResidueBytes(Data(repeating: 0x71, count: 10), at: ollamaDir.appendingPathComponent("top.bin"))
    try setResidueModificationDate(t1, at: ollamaDir.appendingPathComponent("top.bin"))
    let nestedFile = ollamaDir.appendingPathComponent("nested/mid.bin")
    try writeResidueBytes(Data(repeating: 0x72, count: 20), at: nestedFile)
    try setResidueModificationDate(t2, at: nestedFile)
    try fm.createSymbolicLink(
        at: ollamaDir.appendingPathComponent("link-file"),
        withDestinationURL: outsideFile
    )
    try fm.createSymbolicLink(
        at: ollamaDir.appendingPathComponent("link-dir"),
        withDestinationURL: outsideDir
    )
    try makeResidueFIFO(at: ollamaDir.appendingPathComponent("pipe"))
    try fm.createDirectory(at: locked, withIntermediateDirectories: false)
    try Data(repeating: 0x73, count: 999).write(to: locked.appendingPathComponent("hidden.bin"))
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
    try setResidueModificationDate(laterDirectoryDate, at: ollamaDir)

    let report = fx.scan()

    #expect(report.checkedTools == 6)
    #expect(report.residues.map(\.id) == ["claude-code|.claude", "codex|.codex", "ollama|.ollama"])

    let claude = report.residues[0]
    #expect(claude.logicalBytes == UInt64(claudeData.count))
    #expect(!claude.isPartial)
    #expect(claude.lastModified == t3)

    let codex = report.residues[1]
    #expect(codex.logicalBytes == 0)
    #expect(!codex.isPartial)
    #expect(codex.lastModified == t4)

    let ollama = report.residues[2]
    #expect(ollama.logicalBytes == 30)
    #expect(ollama.isPartial)
    #expect(ollama.lastModified == t2)
    #expect(report.incomplete.contains(where: { $0.contains("link-file") && $0.contains("符号链接") }))
    #expect(report.incomplete.contains(where: { $0.contains("link-dir") && $0.contains("符号链接") }))
    #expect(report.incomplete.contains(where: { $0.contains("pipe") && $0.contains("特殊文件") }))
    #expect(report.incomplete.contains(where: { $0.contains(".ollama/locked") }))

    // 只读与外部内容保持原样。
    #expect(try Data(contentsOf: claudeFile) == claudeData)
    #expect(try Data(contentsOf: outsideFile) == outsideData)
    #expect(try fm.destinationOfSymbolicLink(atPath: ollamaDir.appendingPathComponent("link-file").path) == outsideFile.path)
    let described = String(describing: report)
    #expect(!described.contains("SECRET"))
    #expect(!described.contains(fx.home.path))
    #expect(!described.contains(outside.path))
}

@Test func uninstalledResidueHonorsEntryLimitAndDeadline() throws {
    let fx = try ResidueFixture("limits")
    defer { fx.cleanup() }

    let claudeDir = fx.home.appendingPathComponent(".claude", isDirectory: true)
    for index in 0..<3 {
        try writeResidueBytes(
            Data(repeating: 0x61, count: 10),
            at: claudeDir.appendingPathComponent("f\(index).bin")
        )
    }
    try writeResidueBytes(Data(repeating: 0x62, count: 7), at: fx.home.appendingPathComponent(".ollama"))

    let limited = fx.scan(entryLimit: 2)
    #expect(limited.checkedTools == 6)
    #expect(limited.residues.map(\.id) == ["claude-code|.claude", "ollama|.ollama"])
    let limitedClaude = limited.residues[0]
    #expect(limitedClaude.isPartial)
    #expect(limitedClaude.logicalBytes == 20)
    #expect(limited.incomplete.contains(where: { $0.contains("条目上限") }))
    let limitedOllama = limited.residues[1]
    #expect(!limitedOllama.isPartial)
    #expect(limitedOllama.logicalBytes == 7)

    let zeroLimit = fx.scan(entryLimit: 0)
    #expect(zeroLimit.checkedTools == 6)
    let zeroClaude = try #require(zeroLimit.residues.first { $0.id == "claude-code|.claude" })
    #expect(zeroClaude.isPartial)
    #expect(zeroClaude.logicalBytes == 0)
    #expect(zeroLimit.incomplete.contains(where: { $0.contains("条目上限") }))
    #expect(zeroLimit.residues.first { $0.id == "ollama|.ollama" }?.logicalBytes == 7)

    let expired = fx.scan(deadlineSeconds: 0)
    #expect(expired.checkedTools == 0)
    #expect(expired.residues.isEmpty)
    #expect(expired.incomplete.count == 1)
    #expect(expired.incomplete[0].contains("时间预算"))
}

@Test func uninstalledResidueHandlesEmptyMissingAndLinkedHome() throws {
    let fm = FileManager.default
    let fx = try ResidueFixture("homes")
    defer { fx.cleanup() }

    let empty = fx.scan()
    #expect(empty.residues.isEmpty)
    #expect(empty.checkedTools == 6)
    #expect(empty.incomplete.isEmpty)

    let missingHome = fx.base.appendingPathComponent("missing-home", isDirectory: true)
    let missing = AIUninstalledResidueAudit.scan(
        home: missingHome,
        applicationDirs: [fx.apps],
        binaryDirs: [fx.bins]
    )
    #expect(missing.residues.isEmpty)
    #expect(missing.checkedTools == 6)
    #expect(missing.incomplete.isEmpty)

    let targetHome = fx.base.appendingPathComponent("target-home", isDirectory: true)
    try writeResidueBytes(Data([1]), at: targetHome.appendingPathComponent(".claude/x.bin"))
    let linkedHome = fx.base.appendingPathComponent("linked-home", isDirectory: true)
    try fm.createSymbolicLink(at: linkedHome, withDestinationURL: targetHome)
    let linked = AIUninstalledResidueAudit.scan(
        home: linkedHome,
        applicationDirs: [fx.apps],
        binaryDirs: [fx.bins]
    )
    #expect(linked.residues.isEmpty)
    #expect(linked.checkedTools == 0)
    #expect(linked.incomplete.contains(where: { $0.contains("符号链接") }))

    let invalid = AIUninstalledResidueAudit.scan(
        home: URL(string: "https://example.com")!,
        applicationDirs: [fx.apps],
        binaryDirs: [fx.bins]
    )
    #expect(invalid.residues.isEmpty)
    #expect(invalid.checkedTools == 0)
    #expect(!invalid.incomplete.isEmpty)
}
