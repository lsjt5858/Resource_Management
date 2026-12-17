import Darwin
import Foundation
import Testing
@testable import ResourceCore

// F142 / F144 · 系统维护只读检测。所有用例均指向临时 fixture 目录，
// 不读取宿主 LaunchAgents / Library，不派生任何外部进程，不执行 plist 引用的程序。

private struct FixtureError: Error {}

private func makeTemporaryRoot(_ label: String) throws -> URL {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("\(label)-\(UUID())", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    return root
}

private func writePlist(_ object: Any, to url: URL) throws {
    let data = try PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)
    try data.write(to: url)
}

private func setModificationDate(_ date: Date, at url: URL) throws {
    var times = [timespec](repeating: timespec(), count: 2)
    let interval = date.timeIntervalSince1970
    let seconds = Int(interval.rounded(.down))
    let nanos = Int(((interval - Double(seconds)) * 1_000_000_000).rounded())
    let value = timespec(
        tv_sec: seconds + nanos / 1_000_000_000,
        tv_nsec: nanos % 1_000_000_000
    )
    times[0] = value
    times[1] = value
    let result = times.withUnsafeBufferPointer { buffer in
        utimensat(AT_FDCWD, url.path, buffer.baseAddress, 0)
    }
    guard result == 0 else { throw FixtureError() }
}

private func modificationDate(of url: URL) throws -> Date {
    var status = stat()
    guard lstat(url.path, &status) == 0 else { throw FixtureError() }
    return Date(
        timeIntervalSince1970:
            TimeInterval(status.st_mtimespec.tv_sec)
            + TimeInterval(status.st_mtimespec.tv_nsec) / 1_000_000_000
    )
}

// MARK: - F142 LaunchdProgramAudit

@Test func launchdAuditFindsMissingProgramsAndCountsCheckedAndUnverifiable() throws {
    let fm = FileManager.default
    let root = try makeTemporaryRoot("launchd-audit")
    defer { try? fm.removeItem(at: root) }
    let agents = root.appendingPathComponent("LaunchAgents", isDirectory: true)
    let daemons = root.appendingPathComponent("LaunchDaemons", isDirectory: true)
    let appDir = root.appendingPathComponent("App/Contents/MacOS", isDirectory: true)
    try fm.createDirectory(at: agents, withIntermediateDirectories: true)
    try fm.createDirectory(at: daemons, withIntermediateDirectories: true)
    try fm.createDirectory(at: appDir, withIntermediateDirectories: true)

    // 存在的程序故意不带可执行位：检测只做 stat，不检查权限位，不得误报缺失。
    let existingProgram = appDir.appendingPathComponent("present-tool")
    try Data("#!/bin/sh\n".utf8).write(to: existingProgram)
    try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: existingProgram.path)

    let missingA = root.appendingPathComponent("Missing/Alpha.app/Contents/MacOS/alpha").path
    let missingB = root.appendingPathComponent("Missing/Beta.app/Contents/MacOS/beta").path
    let missingDaemon = root.appendingPathComponent("Missing/Daemon/daemon").path

    // Program 为不存在的绝对路径 + Label。
    try writePlist(
        ["Label": "dev.example.alpha", "Program": missingA],
        to: agents.appendingPathComponent("b-alpha.plist")
    )
    // ProgramArguments 第一项为存在文件 + 额外参数 + 环境变量。
    try writePlist(
        [
            "Label": "dev.example.present",
            "ProgramArguments": [existingProgram.path, "--flag", "value"],
            "EnvironmentVariables": ["SECRET_TOKEN": "SECRET_VALUE"]
        ],
        to: agents.appendingPathComponent("a-present.plist")
    )
    // Program 非空时优先于 ProgramArguments。
    try writePlist(
        [
            "Label": "dev.example.prefer-program",
            "Program": missingB,
            "ProgramArguments": [existingProgram.path]
        ],
        to: agents.appendingPathComponent("c-prefer.plist")
    )
    // 相对路径、裸命令、波浪线路径：无法静态核验，不计缺失。
    try writePlist(
        ["Label": "dev.example.relative", "Program": "Contents/MacOS/relative"],
        to: agents.appendingPathComponent("relative.plist")
    )
    try writePlist(
        ["Label": "dev.example.bare", "ProgramArguments": ["python3", "-m", "http.server"]],
        to: agents.appendingPathComponent("bare.plist")
    )
    try writePlist(
        ["Label": "dev.example.tilde", "Program": "~/bin/tool"],
        to: agents.appendingPathComponent("tilde.plist")
    )
    // 缺少 Label 的 daemon 配置：label 为 nil，仍计入 checked 与 finding。
    try writePlist(
        ["Program": missingDaemon],
        to: daemons.appendingPathComponent("daemon.plist")
    )

    let report = LaunchdProgramAudit.audit(roots: [
        .init(domain: .localAgent, url: agents),
        .init(domain: .localDaemon, url: daemons)
    ])

    #expect(report.checked == 4)
    #expect(report.skippedUnverifiable == 3)
    #expect(report.malformed == 0)
    #expect(report.unreadable == 0)
    #expect(report.incomplete.isEmpty)
    #expect(report.checkedSources == [agents.path, daemons.path])

    // 稳定排序：domain.rawValue、fileName、programPath。
    #expect(report.findings.map(\.fileName) == ["b-alpha.plist", "c-prefer.plist", "daemon.plist"])

    let first = report.findings[0]
    #expect(first.id == agents.appendingPathComponent("b-alpha.plist").path)
    #expect(first.domain == .localAgent)
    #expect(first.label == "dev.example.alpha")
    #expect(first.programPath == missingA)

    #expect(report.findings[1].label == "dev.example.prefer-program")
    #expect(report.findings[1].programPath == missingB)

    #expect(report.findings[2].id == daemons.appendingPathComponent("daemon.plist").path)
    #expect(report.findings[2].domain == .localDaemon)
    #expect(report.findings[2].label == nil)
    #expect(report.findings[2].programPath == missingDaemon)

    // 环境变量与额外参数不进入报告。
    #expect(!String(describing: report).contains("SECRET"))
}

@Test func launchdAuditSeparatesMalformedUnreadableAndSkipsLinksAndNestedEntries() throws {
    let fm = FileManager.default
    let root = try makeTemporaryRoot("launchd-shapes")
    defer {
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        try? fm.removeItem(at: root)
    }
    let agents = root.appendingPathComponent("LaunchAgents", isDirectory: true)
    let outside = root.appendingPathComponent("outside", isDirectory: true)
    try fm.createDirectory(at: agents, withIntermediateDirectories: true)
    try fm.createDirectory(at: outside, withIntermediateDirectories: true)

    // 指向目录外的符号链接目标：必须保持原样且不被跟随。
    let externalTarget = outside.appendingPathComponent("external.plist")
    let externalBody = try PropertyListSerialization.data(
        fromPropertyList: [
            "Label": "dev.example.external",
            "Program": "/definitely/missing/external/tool"
        ] as [String: Any],
        format: .xml, options: 0
    )
    try externalBody.write(to: externalTarget)

    // 非法 plist。
    try Data("not a plist".utf8).write(to: agents.appendingPathComponent("broken.plist"))
    // 非字典根对象（binary plist）。
    let arrayPlist = try PropertyListSerialization.data(
        fromPropertyList: ["Label", "value"], format: .binary, options: 0
    )
    try arrayPlist.write(to: agents.appendingPathComponent("array.plist"))
    // 000 权限文件：打开失败计入 unreadable。
    let blocked = agents.appendingPathComponent("blocked.plist")
    try writePlist(
        ["Label": "dev.example.blocked", "Program": "/missing/blocked/tool"], to: blocked
    )
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: blocked.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: blocked.path) }
    // 符号链接 plist：不跟随、不解析。
    let link = agents.appendingPathComponent("link.plist")
    try fm.createSymbolicLink(at: link, withDestinationURL: externalTarget)
    // 子目录与非 plist 文件：不递归、不处理。
    let nested = agents.appendingPathComponent("nested", isDirectory: true)
    try fm.createDirectory(at: nested, withIntermediateDirectories: false)
    try writePlist(
        ["Label": "dev.example.nested", "Program": "/missing/nested/tool"],
        to: nested.appendingPathComponent("inner.plist")
    )
    try Data("notes".utf8).write(to: agents.appendingPathComponent("notes.txt"))
    // 超过单文件大小上限：按无法读取处理，不整体读入。
    try Data(repeating: 0x41, count: 600 * 1024)
        .write(to: agents.appendingPathComponent("huge.plist"))

    let report = LaunchdProgramAudit.audit(roots: [.init(domain: .localAgent, url: agents)])

    #expect(report.findings.isEmpty)
    #expect(report.checked == 0)
    #expect(report.skippedUnverifiable == 0)
    #expect(report.malformed == 2)
    #expect(report.unreadable == 2)
    #expect(report.checkedSources == [agents.path])
    #expect(report.incomplete.contains(where: { $0.contains("link.plist") }))

    // 外部链接目标保持原样，符号链接未被替换。
    #expect(try Data(contentsOf: externalTarget) == externalBody)
    #expect(try fm.destinationOfSymbolicLink(atPath: link.path) == externalTarget.path)
}

@Test func launchdAuditHandlesMissingEmptyAndUnreadableDirectories() throws {
    let fm = FileManager.default
    let root = try makeTemporaryRoot("launchd-dirs")
    defer {
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        try? fm.removeItem(at: root)
    }
    let missing = root.appendingPathComponent("absent", isDirectory: true)
    let empty = root.appendingPathComponent("empty", isDirectory: true)
    try fm.createDirectory(at: empty, withIntermediateDirectories: false)
    let blocked = root.appendingPathComponent("blocked", isDirectory: true)
    try fm.createDirectory(at: blocked, withIntermediateDirectories: false)
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: blocked.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: blocked.path) }

    let report = LaunchdProgramAudit.audit(roots: [
        .init(domain: .userAgent, url: missing),
        .init(domain: .localAgent, url: empty),
        .init(domain: .localDaemon, url: blocked)
    ])

    #expect(report.findings.isEmpty)
    #expect(report.checked == 0)
    #expect(report.skippedUnverifiable == 0)
    #expect(report.malformed == 0)
    #expect(report.unreadable == 0)
    // 目录不存在静默跳过；空目录成功检查。
    #expect(report.checkedSources == [empty.path])
    #expect(report.incomplete.count == 1)
    #expect(report.incomplete[0].contains(blocked.path))
}

@Test func launchdAuditHonorsLimitsAndDeadlineWithoutCrashing() throws {
    let fm = FileManager.default
    let root = try makeTemporaryRoot("launchd-limits")
    defer { try? fm.removeItem(at: root) }
    let agents = root.appendingPathComponent("LaunchAgents", isDirectory: true)
    try fm.createDirectory(at: agents, withIntermediateDirectories: true)
    for index in 0..<3 {
        try writePlist(
            [
                "Label": "dev.example.limit.\(index)",
                "Program": "/missing/limit-\(index)/tool"
            ],
            to: agents.appendingPathComponent("limit-\(index).plist")
        )
    }

    let limited = LaunchdProgramAudit.audit(roots: [.init(domain: .localAgent, url: agents)], limit: 1)
    #expect(limited.checked == 1)
    #expect(limited.findings.count == 1)
    #expect(limited.incomplete.count == 1)
    #expect(limited.findings[0].programPath.hasPrefix("/missing/limit-"))

    let zero = LaunchdProgramAudit.audit(roots: [.init(domain: .localAgent, url: agents)], limit: 0)
    #expect(zero.checked == 0)
    #expect(zero.findings.isEmpty)
    #expect(zero.checkedSources == [agents.path])
    #expect(zero.incomplete.count == 1)

    let expired = LaunchdProgramAudit.audit(
        roots: [.init(domain: .localAgent, url: agents)], deadlineSeconds: 0
    )
    #expect(expired.checked == 0)
    #expect(expired.findings.isEmpty)
    #expect(expired.checkedSources.isEmpty)
    #expect(expired.incomplete.count == 1)
}

@Test func launchdAuditNeverSurfacesEnvironmentOrExtraArguments() throws {
    let fm = FileManager.default
    let root = try makeTemporaryRoot("launchd-secrets")
    defer { try? fm.removeItem(at: root) }
    let agents = root.appendingPathComponent("LaunchAgents", isDirectory: true)
    try fm.createDirectory(at: agents, withIntermediateDirectories: true)
    try writePlist(
        [
            "Label": "dev.example.secret",
            "Program": "/missing/secret-tool",
            "ProgramArguments": ["/bin/sh", "-c", "SECRET_ARGUMENT_VALUE"],
            "EnvironmentVariables": ["SECRET_TOKEN": "SECRET_TOKEN_VALUE"],
            "WorkingDirectory": "/SECRET_WORKING_DIRECTORY"
        ],
        to: agents.appendingPathComponent("secret.plist")
    )

    let report = LaunchdProgramAudit.audit(roots: [.init(domain: .localAgent, url: agents)])
    #expect(report.findings.count == 1)
    #expect(report.findings[0].label == "dev.example.secret")
    #expect(report.findings[0].programPath == "/missing/secret-tool")
    #expect(!String(describing: report).contains("SECRET"))
    let fields = Mirror(reflecting: report.findings[0]).children.compactMap(\.label).sorted()
    #expect(fields == ["domain", "fileName", "id", "label", "programPath"])
}

// MARK: - F144 SavedWindowStateAudit

@Test func savedWindowStateUsesStrictThresholdAndSortsOldestFirst() throws {
    let fm = FileManager.default
    let root = try makeTemporaryRoot("saved-window-boundary")
    defer { try? fm.removeItem(at: root) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let day: TimeInterval = 86_400

    func makeDirectory(_ name: String) throws -> URL {
        let dir = root.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        return dir
    }

    let exact30 = try makeDirectory("exact30")
    let inside = try makeDirectory("inside")
    let old31 = try makeDirectory("old31")
    let older40 = try makeDirectory("older40")
    let mid35 = try makeDirectory("mid35")

    // 候选目录内的嵌套普通文件；先写内容，再统一设置目录 mtime。
    let topFile = old31.appendingPathComponent("top.dat")
    let topData = Data(repeating: 0x5A, count: 128)
    try topData.write(to: topFile)
    let nestedDir = old31.appendingPathComponent("Nested", isDirectory: true)
    try fm.createDirectory(at: nestedDir, withIntermediateDirectories: false)
    let nestedFile = nestedDir.appendingPathComponent("nested.dat")
    let nestedData = Data(repeating: 0x33, count: 64)
    try nestedData.write(to: nestedFile)

    try setModificationDate(now.addingTimeInterval(-(30 * day)), at: exact30)
    try setModificationDate(now.addingTimeInterval(-(30 * day - 1)), at: inside)
    try setModificationDate(now.addingTimeInterval(-(30 * day + 1)), at: old31)
    try setModificationDate(now.addingTimeInterval(-40 * day), at: older40)
    try setModificationDate(now.addingTimeInterval(-35 * day), at: mid35)
    let nestedDirBefore = try modificationDate(of: nestedDir)
    let topBefore = try modificationDate(of: topFile)
    let nestedBefore = try modificationDate(of: nestedFile)

    let report = SavedWindowStateAudit.scan(root: root, now: now, days: 30)

    #expect(!report.rootMissing)
    #expect(report.scanned == 5)
    #expect(report.incomplete.isEmpty)
    // 恰好等于 30 天与小于 30 天均不是候选；候选按 lastModified 升序。
    #expect(report.candidates.map(\.id) == ["older40", "mid35", "old31"])
    #expect(report.candidates.allSatisfy { $0.lastModified != nil })
    #expect(report.candidates[0].lastModified == now.addingTimeInterval(-40 * day))
    #expect(report.candidates[1].lastModified == now.addingTimeInterval(-35 * day))

    let candidate = try #require(report.candidates.first { $0.id == "old31" })
    #expect(candidate.logicalBytes == 128 + 64)
    #expect(!candidate.isPartial)
    #expect(candidate.lastModified == now.addingTimeInterval(-(30 * day + 1)))
    #expect(!report.candidates.contains { $0.id == "exact30" || $0.id == "inside" })

    // 内容与时间均未被检测修改。
    #expect(try Data(contentsOf: topFile) == topData)
    #expect(try Data(contentsOf: nestedFile) == nestedData)
    #expect(try modificationDate(of: topFile) == topBefore)
    #expect(try modificationDate(of: nestedFile) == nestedBefore)
    #expect(try modificationDate(of: nestedDir) == nestedDirBefore)
    #expect(try modificationDate(of: exact30) == now.addingTimeInterval(-(30 * day)))
}

@Test func savedWindowStateTreatsNonPositiveDaysAsZero() throws {
    let fm = FileManager.default
    let root = try makeTemporaryRoot("saved-window-days")
    defer { try? fm.removeItem(at: root) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    let justNow = root.appendingPathComponent("justNow", isDirectory: true)
    let oneSecondOld = root.appendingPathComponent("oneSecondOld", isDirectory: true)
    try fm.createDirectory(at: justNow, withIntermediateDirectories: false)
    try fm.createDirectory(at: oneSecondOld, withIntermediateDirectories: false)
    try setModificationDate(now, at: justNow)
    try setModificationDate(now.addingTimeInterval(-1), at: oneSecondOld)

    let zeroDays = SavedWindowStateAudit.scan(root: root, now: now, days: 0)
    #expect(zeroDays.scanned == 2)
    #expect(zeroDays.candidates.map(\.id) == ["oneSecondOld"])
    #expect(zeroDays.incomplete.isEmpty)

    let negativeDays = SavedWindowStateAudit.scan(root: root, now: now, days: -3)
    #expect(negativeDays.scanned == 2)
    #expect(negativeDays.candidates.map(\.id) == ["oneSecondOld"])
}

@Test func savedWindowStateSumsNestedFilesAndDoesNotFollowSymlinks() throws {
    let fm = FileManager.default
    let root = try makeTemporaryRoot("saved-window-links")
    let outside = try makeTemporaryRoot("saved-window-outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let oldDate = now.addingTimeInterval(-45 * 86_400)

    let candidate = root.appendingPathComponent("dev.example.preview", isDirectory: true)
    let nested = candidate.appendingPathComponent("Sub/Deeper", isDirectory: true)
    try fm.createDirectory(at: nested, withIntermediateDirectories: true)
    try Data(repeating: 1, count: 10).write(to: candidate.appendingPathComponent("top.bin"))
    try Data(repeating: 2, count: 20).write(to: candidate.appendingPathComponent("Sub/mid.bin"))
    try Data(repeating: 3, count: 30).write(to: nested.appendingPathComponent("deep.bin"))

    let externalFile = outside.appendingPathComponent("external.bin")
    let externalData = Data(repeating: 9, count: 4096)
    try externalData.write(to: externalFile)
    let externalDir = outside.appendingPathComponent("ExternalFolder", isDirectory: true)
    try fm.createDirectory(at: externalDir, withIntermediateDirectories: false)
    let externalFolderData = Data(repeating: 7, count: 2048)
    try externalFolderData.write(to: externalDir.appendingPathComponent("big.bin"))

    let fileLink = candidate.appendingPathComponent("link-file")
    let dirLink = candidate.appendingPathComponent("link-dir")
    try fm.createSymbolicLink(at: fileLink, withDestinationURL: externalFile)
    try fm.createSymbolicLink(at: dirLink, withDestinationURL: externalDir)
    try setModificationDate(oldDate, at: candidate)

    let topLink = root.appendingPathComponent("linked.windowstate")
    try fm.createSymbolicLink(at: topLink, withDestinationURL: externalDir)
    try Data([1]).write(to: root.appendingPathComponent("not-a-directory.txt"))
    let emptyOld = root.appendingPathComponent("empty-old", isDirectory: true)
    try fm.createDirectory(at: emptyOld, withIntermediateDirectories: false)
    try setModificationDate(oldDate, at: emptyOld)

    let report = SavedWindowStateAudit.scan(root: root, now: now, days: 30)

    #expect(!report.rootMissing)
    #expect(report.scanned == 2)
    #expect(report.candidates.map(\.id) == ["dev.example.preview", "empty-old"])

    let candidateRow = try #require(report.candidates.first { $0.id == "dev.example.preview" })
    #expect(candidateRow.logicalBytes == 10 + 20 + 30)
    #expect(candidateRow.isPartial)
    let emptyRow = try #require(report.candidates.first { $0.id == "empty-old" })
    #expect(emptyRow.logicalBytes == 0)
    #expect(!emptyRow.isPartial)

    #expect(report.incomplete.contains(where: { $0.contains("link-file") }))
    #expect(report.incomplete.contains(where: { $0.contains("link-dir") }))
    #expect(report.incomplete.contains(where: { $0.contains("linked.windowstate") }))
    #expect(!report.candidates.contains { $0.id == "linked.windowstate" })

    // 链接目标与外部内容保持原样，符号链接未被替换。
    #expect(try Data(contentsOf: externalFile) == externalData)
    #expect(try Data(contentsOf: externalDir.appendingPathComponent("big.bin")) == externalFolderData)
    #expect(try fm.destinationOfSymbolicLink(atPath: fileLink.path) == externalFile.path)
    #expect(try fm.destinationOfSymbolicLink(atPath: topLink.path) == externalDir.path)
}

@Test func savedWindowStateHandlesMissingEmptyUnreadableRootsAndBounds() throws {
    let fm = FileManager.default
    let root = try makeTemporaryRoot("saved-window-roots")
    defer {
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        try? fm.removeItem(at: root)
    }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let oldDate = now.addingTimeInterval(-40 * 86_400)

    let missingRoot = root.appendingPathComponent("missing", isDirectory: true)
    let missingReport = SavedWindowStateAudit.scan(root: missingRoot, now: now)
    #expect(missingReport.rootMissing)
    #expect(missingReport.candidates.isEmpty)
    #expect(missingReport.scanned == 0)
    #expect(missingReport.incomplete.isEmpty)

    let fileRoot = root.appendingPathComponent("file-root")
    try Data([1]).write(to: fileRoot)
    let fileReport = SavedWindowStateAudit.scan(root: fileRoot, now: now)
    #expect(fileReport.rootMissing)
    #expect(fileReport.candidates.isEmpty)
    #expect(fileReport.incomplete.isEmpty)

    let emptyRoot = root.appendingPathComponent("empty-root", isDirectory: true)
    try fm.createDirectory(at: emptyRoot, withIntermediateDirectories: false)
    let emptyReport = SavedWindowStateAudit.scan(root: emptyRoot, now: now)
    #expect(!emptyReport.rootMissing)
    #expect(emptyReport.candidates.isEmpty)
    #expect(emptyReport.scanned == 0)
    #expect(emptyReport.incomplete.isEmpty)

    let blockedRoot = root.appendingPathComponent("blocked-root", isDirectory: true)
    try fm.createDirectory(at: blockedRoot, withIntermediateDirectories: false)
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: blockedRoot.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: blockedRoot.path) }
    let blockedReport = SavedWindowStateAudit.scan(root: blockedRoot, now: now)
    #expect(!blockedReport.rootMissing)
    #expect(blockedReport.candidates.isEmpty)
    #expect(blockedReport.incomplete.count == 1)

    let scanRoot = root.appendingPathComponent("limit-root", isDirectory: true)
    try fm.createDirectory(at: scanRoot, withIntermediateDirectories: false)
    for index in 0..<3 {
        let dir = scanRoot.appendingPathComponent("old-\(index)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        try Data([1, 2, 3]).write(to: dir.appendingPathComponent("state.bin"))
        try setModificationDate(oldDate, at: dir)
    }

    let zeroLimit = SavedWindowStateAudit.scan(root: scanRoot, now: now, limit: 0)
    #expect(!zeroLimit.rootMissing)
    #expect(zeroLimit.scanned == 0)
    #expect(zeroLimit.candidates.isEmpty)
    #expect(zeroLimit.incomplete.count == 1)

    let oneLimit = SavedWindowStateAudit.scan(root: scanRoot, now: now, limit: 1)
    #expect(oneLimit.scanned == 1)
    #expect(oneLimit.candidates.count == 1)
    #expect(oneLimit.candidates[0].logicalBytes == 3)
    #expect(oneLimit.incomplete.count == 1)

    let expired = SavedWindowStateAudit.scan(root: scanRoot, now: now, deadlineSeconds: 0)
    #expect(!expired.rootMissing)
    #expect(expired.scanned == 0)
    #expect(expired.candidates.isEmpty)
    #expect(expired.incomplete.count == 1)
}
