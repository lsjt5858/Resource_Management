import Darwin
import Foundation
import Testing
@testable import ResourceCore

// F143 / F149 / F152 / F154 · 系统优化只读检查。所有用例只在临时夹具目录中运行，
// 不访问真实 HOME、偏好设置、Spotlight 规则或数据库，也不执行真实 sqlite3。

private func oaRoot(_ label: String) throws -> URL {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("optimize-audit-\(label)-\(UUID())", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    return root
}

@discardableResult
private func oaDirectory(_ root: URL, _ relative: String) throws -> URL {
    let url = root.appendingPathComponent(relative, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func oaAllStrings(_ value: Any) -> [String] {
    if let string = value as? String { return [string] }
    let mirror = Mirror(reflecting: value)
    switch mirror.displayStyle {
    case .optional:
        guard let child = mirror.children.first else { return [] }
        return oaAllStrings(child.value)
    case .collection, .set, .struct, .class, .tuple, .enum:
        return mirror.children.flatMap { oaAllStrings($0.value) }
    default:
        return []
    }
}

private func oaMalformedPlist() -> Data {
    // "broken" 这类纯文本是合法 OpenStep 属性列表；用截断 XML 才能同时让
    // 系统解析器与 plutil -lint 判定为损坏。
    Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict><key>broken</key><string>unterminated".utf8)
}

private func oaWritePlist(_ object: Any, to url: URL) throws {
    let data = try PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)
    try data.write(to: url)
}

private func oaBundleIdentifier(_ root: URL, _ relative: String, bundleID: String) throws {
    let contents = try oaDirectory(root, relative + "/Contents")
    try oaWritePlist(
        ["CFBundleIdentifier": bundleID, "CFBundleShortVersionString": "1.0"],
        to: contents.appendingPathComponent("Info.plist")
    )
}

private enum OAStubError: Error, Sendable {
    case failed
}

private actor OARunnerRecorder {
    struct Call: Sendable {
        let executable: String
        let arguments: [String]
        let timeout: TimeInterval
        let cap: UInt64
        let environment: [String]
    }

    private var calls: [Call] = []

    func append(_ call: Call) {
        calls.append(call)
    }

    func count() -> Int {
        calls.count
    }

    func first() -> Call? {
        calls.first
    }
}

// MARK: - F143 下载隔离记录

@Test func quarantineAuditReadsOnlyCountWithReadOnlySQLiteArguments() async throws {
    let root = try oaRoot("quarantine-count")
    defer { try? FileManager.default.removeItem(at: root) }
    let database = root.appendingPathComponent(QuarantineHistoryAudit.databaseRelativePath)
    try FileManager.default.createDirectory(
        at: database.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    let originalBytes = Data("SECRET-QUARANTINE-CONTENT".utf8)
    try originalBytes.write(to: database)

    let recorder = OARunnerRecorder()
    let report = await QuarantineHistoryAudit.scan(root: root) { executable, arguments, timeout, cap, environment in
        await recorder.append(.init(
            executable: executable.path,
            arguments: arguments,
            timeout: timeout,
            cap: cap,
            environment: environment
        ))
        return BoundedReadCommand.Result(status: 0, stdout: Data("42\n".utf8), stderr: Data())
    }
    #expect(report.state == .entries(42))
    #expect(report.databasePath == QuarantineHistoryAudit.databaseRelativePath)
    #expect(await recorder.count() == 1)
    let call = try #require(await recorder.first())
    #expect(call.executable == "/usr/bin/sqlite3")
    #expect(call.arguments == [
        "-readonly",
        database.standardizedFileURL.path,
        "SELECT COUNT(*) FROM LSQuarantineEvent;"
    ])
    #expect(call.timeout <= 2 && call.timeout > 0)
    #expect(call.cap == 64 * 1024)
    #expect(call.environment.isEmpty)
    #expect(try Data(contentsOf: database) == originalBytes)

    let strings = oaAllStrings(report)
    #expect(strings.allSatisfy { !$0.contains("SECRET-QUARANTINE-CONTENT") })
    #expect(strings.allSatisfy { !$0.contains(root.path) })

    let zero = await QuarantineHistoryAudit.scan(root: root) { _, _, _, _, _ in
        BoundedReadCommand.Result(status: 0, stdout: Data("0\n".utf8), stderr: Data())
    }
    #expect(zero.state == .empty)

    let padded = await QuarantineHistoryAudit.scan(root: root) { _, _, _, _, _ in
        BoundedReadCommand.Result(status: 0, stdout: Data(" 7 \n".utf8), stderr: Data())
    }
    #expect(padded.state == .entries(7))
    #expect(QuarantineHistoryAudit.note.contains("只读"))
}

@Test func quarantineAuditSkipsMissingLinkedAndUnreadableDatabases() async throws {
    let fm = FileManager.default
    let root = try oaRoot("quarantine-files")
    let outside = try oaRoot("quarantine-outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }
    let recorder = OARunnerRecorder()
    let runner: QuarantineHistoryAudit.CommandRunner = { executable, arguments, timeout, cap, environment in
        await recorder.append(.init(
            executable: executable.path,
            arguments: arguments,
            timeout: timeout,
            cap: cap,
            environment: environment
        ))
        return BoundedReadCommand.Result(status: 0, stdout: Data("1\n".utf8), stderr: Data())
    }

    let missing = await QuarantineHistoryAudit.scan(root: root, runner: runner)
    #expect(missing.state == .databaseMissing)
    #expect(await recorder.count() == 0)

    let database = root.appendingPathComponent(QuarantineHistoryAudit.databaseRelativePath)
    try fm.createDirectory(at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
    let outsideFile = outside.appendingPathComponent("outside.db")
    try Data("not a database".utf8).write(to: outsideFile)
    try fm.createSymbolicLink(at: database, withDestinationURL: outsideFile)
    let linked = await QuarantineHistoryAudit.scan(root: root, runner: runner)
    #expect(linked.state == .unavailable("数据库路径是符号链接或非普通文件，未跟随"))
    #expect(await recorder.count() == 0)

    try fm.removeItem(at: database)
    try fm.createDirectory(at: database, withIntermediateDirectories: false)
    let directory = await QuarantineHistoryAudit.scan(root: root, runner: runner)
    #expect(directory.state == .unavailable("数据库路径是符号链接或非普通文件，未跟随"))
    #expect(await recorder.count() == 0)

    try fm.removeItem(at: database)
    try Data("placeholder".utf8).write(to: database)
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: database.path)
    let unreadable = await QuarantineHistoryAudit.scan(root: root, runner: runner)
    try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: database.path)
    #expect(unreadable.state == .unavailable("数据库没有读取权限"))
    #expect(await recorder.count() == 0)
}

@Test func quarantineAuditMapsRunnerFailuresTimeoutsAndCancellation() async throws {
    let root = try oaRoot("quarantine-failures")
    defer { try? FileManager.default.removeItem(at: root) }
    let database = root.appendingPathComponent(QuarantineHistoryAudit.databaseRelativePath)
    try FileManager.default.createDirectory(
        at: database.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try Data("placeholder".utf8).write(to: database)

    func stateFor(_ runner: @escaping QuarantineHistoryAudit.CommandRunner) async -> QuarantineHistoryAudit.State {
        await QuarantineHistoryAudit.scan(root: root, runner: runner).state
    }

    let timeout = await stateFor { _, _, _, _, _ in throw CLIError.timeout }
    #expect(timeout == .unavailable("检查超时"))
    let tooLarge = await stateFor { _, _, _, _, _ in throw CLIError.tooLarge }
    #expect(tooLarge == .unavailable("返回结果超出上限"))
    let failed = await stateFor { _, _, _, _, _ in throw OAStubError.failed }
    #expect(failed == .unavailable("sqlite3 或数据库不可用"))
    let cancelled = await stateFor { _, _, _, _, _ in throw CancellationError() }
    #expect(cancelled == .unavailable("检查已取消"))

    let statusFailure = await stateFor { _, _, _, _, _ in
        BoundedReadCommand.Result(status: 1, stdout: Data("42\n".utf8), stderr: Data())
    }
    #expect(statusFailure == .unavailable("数据库读取失败"))
    let stderrFailure = await stateFor { _, _, _, _, _ in
        BoundedReadCommand.Result(status: 0, stdout: Data("42\n".utf8), stderr: Data("boom".utf8))
    }
    #expect(stderrFailure == .unavailable("数据库读取失败"))
    for bad in ["abc\n", "", "-1\n", "12 34\n", "999999999999999999999999\n"] {
        let result = await stateFor { _, _, _, _, _ in
            BoundedReadCommand.Result(status: 0, stdout: Data(bad.utf8), stderr: Data())
        }
        #expect(result == .unavailable("返回结果无法识别"))
    }

    let recorder = OARunnerRecorder()
    let zero = await QuarantineHistoryAudit.scan(root: root, deadlineSeconds: 0) { executable, arguments, timeout, cap, environment in
        await recorder.append(.init(
            executable: executable.path,
            arguments: arguments,
            timeout: timeout,
            cap: cap,
            environment: environment
        ))
        return BoundedReadCommand.Result(status: 0, stdout: Data("1\n".utf8), stderr: Data())
    }
    #expect(zero.state == .unavailable("检查时间预算已耗尽"))
    #expect(await recorder.count() == 0)

    let preCancelled = await Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return await QuarantineHistoryAudit.scan(root: root) { executable, arguments, timeout, cap, environment in
            await recorder.append(.init(
                executable: executable.path,
                arguments: arguments,
                timeout: timeout,
                cap: cap,
                environment: environment
            ))
            return BoundedReadCommand.Result(status: 0, stdout: Data("1\n".utf8), stderr: Data())
        }
    }.value
    #expect(preCancelled.state == .unavailable("检查已取消"))
    #expect(await recorder.count() == 0)
}

// MARK: - F149 Spotlight 规则

@Test func spotlightRuleAuditSeparatesAppRulesFromSystemAndBuiltinRules() throws {
    let root = try oaRoot("spotlight-rules")
    defer { try? FileManager.default.removeItem(at: root) }
    let prefDir = try oaDirectory(root, "Library/Preferences")
    let plistURL = prefDir.appendingPathComponent("com.apple.Spotlight.plist")
    let rules = [
        "System.iphoneApps",
        "com.apple.Safari",
        "Custom.relatedContents",
        "not-reverse-dns",
        "com.example.installed",
        "com.example.gone",
        "com.example.also.gone",
        "com.example..bad"
    ]
    try oaWritePlist(["EnabledPreferenceRules": rules], to: plistURL)
    let originalBytes = try Data(contentsOf: plistURL)

    let apps = try oaDirectory(root, "Applications")
    try oaBundleIdentifier(root, "Applications/Installed.app", bundleID: "com.example.installed")
    let extraRoot = try oaDirectory(root, "ExtraApps")
    try oaBundleIdentifier(root, "ExtraApps/Other.app", bundleID: "com.example.other")
    let missingRoot = root.appendingPathComponent("MissingApps", isDirectory: true)

    let report = SpotlightRuleAudit.scan(
        root: root,
        appRoots: [apps, extraRoot, missingRoot]
    )
    #expect(report.available)
    #expect(report.reason == nil)
    #expect(report.checkedRules == 8)
    #expect(report.keptRules == 6)
    #expect(report.candidateRules == ["com.example.gone", "com.example.also.gone"])
    #expect(report.appScanIncomplete == false)
    #expect(report.incomplete.isEmpty)
    #expect(try Data(contentsOf: plistURL) == originalBytes)

    let strings = oaAllStrings(report)
    #expect(strings.allSatisfy { !$0.contains(root.path) })
    #expect(SpotlightRuleAudit.isAppShapedRule("com.example.app"))
    #expect(!SpotlightRuleAudit.isAppShapedRule("Custom.relatedContents"))
    #expect(!SpotlightRuleAudit.isAppShapedRule("System.iphoneApps"))
    #expect(!SpotlightRuleAudit.isAppShapedRule("not-reverse-dns"))
    #expect(SpotlightRuleAudit.note.contains("只读"))
}

@Test func spotlightRuleAuditHandlesMissingCorruptLinkedPreferencesAndIncompleteAppScan() throws {
    let fm = FileManager.default
    let root = try oaRoot("spotlight-invalid")
    let outside = try oaRoot("spotlight-outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }
    let prefDir = try oaDirectory(root, "Library/Preferences")
    let plistURL = prefDir.appendingPathComponent("com.apple.Spotlight.plist")

    let missing = SpotlightRuleAudit.scan(root: root, appRoots: [])
    #expect(missing.available)
    #expect(missing.checkedRules == 0)
    #expect(missing.keptRules == 0)
    #expect(missing.candidateRules.isEmpty)
    #expect(missing.incomplete.isEmpty)

    try Data("not a plist".utf8).write(to: plistURL)
    let corrupt = SpotlightRuleAudit.scan(root: root, appRoots: [])
    #expect(corrupt.available == false)
    #expect(corrupt.reason == "Spotlight 偏好设置无法解析")

    try oaWritePlist(["EnabledPreferenceRules": "not-an-array"], to: plistURL)
    let wrongType = SpotlightRuleAudit.scan(root: root, appRoots: [])
    #expect(wrongType.available == false)
    #expect(wrongType.reason == "规则列表格式异常")

    try oaWritePlist(["EnabledPreferenceRules": ["com.example.gone", 42] as [Any]], to: plistURL)
    let nonString = SpotlightRuleAudit.scan(root: root, appRoots: [])
    #expect(nonString.available == false)
    #expect(nonString.reason == "规则列表包含非字符串条目")

    try oaWritePlist(["OtherKey": true], to: plistURL)
    let noRules = SpotlightRuleAudit.scan(root: root, appRoots: [])
    #expect(noRules.available)
    #expect(noRules.checkedRules == 0)

    let outsidePlist = outside.appendingPathComponent("spotlight.plist")
    try oaWritePlist(["EnabledPreferenceRules": ["com.example.outside"]], to: outsidePlist)
    try fm.removeItem(at: plistURL)
    try fm.createSymbolicLink(at: plistURL, withDestinationURL: outsidePlist)
    let linked = SpotlightRuleAudit.scan(root: root, appRoots: [])
    #expect(linked.available == false)
    #expect(linked.reason?.contains("符号链接") == true)
    #expect(linked.candidateRules.isEmpty)

    // 应用目录扫描不完整：不把未发现当作可清理候选。
    try fm.removeItem(at: plistURL)
    try oaWritePlist(["EnabledPreferenceRules": ["com.example.gone"]], to: plistURL)
    let apps = try oaDirectory(root, "Applications")
    try Data("dummy".utf8).write(to: apps.appendingPathComponent("dummy.txt"))
    let limited = SpotlightRuleAudit.scan(root: root, appRoots: [apps], entryLimit: 0)
    #expect(limited.available)
    #expect(limited.appScanIncomplete)
    #expect(limited.candidateRules.isEmpty)
    #expect(limited.keptRules == 1)
    #expect(limited.incomplete.contains { $0.contains("条目上限（0）") })

    let linkedRoot = root.appendingPathComponent("LinkedApps", isDirectory: true)
    let outsideApps = try oaDirectory(outside, "Apps")
    try oaBundleIdentifier(outside, "Apps/Installed.app", bundleID: "com.example.gone")
    try fm.createSymbolicLink(at: linkedRoot, withDestinationURL: outsideApps)
    let linkedApps = SpotlightRuleAudit.scan(root: root, appRoots: [linkedRoot])
    #expect(linkedApps.appScanIncomplete)
    #expect(linkedApps.candidateRules.isEmpty)
    #expect(linkedApps.incomplete.contains { $0.contains("符号链接") })

    let zero = SpotlightRuleAudit.scan(root: root, appRoots: [apps], deadlineSeconds: 0)
    #expect(zero.appScanIncomplete)
    #expect(zero.candidateRules.isEmpty)
    #expect(zero.incomplete.contains { $0.contains("超过时间预算") })
}

// MARK: - F152 损坏偏好配置

@Test func brokenPreferenceAuditFindsMalformedThirdPartyPlistsOnly() throws {
    let fm = FileManager.default
    let root = try oaRoot("broken-prefs")
    let outside = try oaRoot("broken-prefs-outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }
    let prefs = try oaDirectory(root, "Library/Preferences")
    let byHost = try oaDirectory(root, "Library/Preferences/ByHost")

    try oaWritePlist(["ok": true], to: prefs.appendingPathComponent("foo.plist"))
    try oaMalformedPlist().write(to: prefs.appendingPathComponent("bar.plist"))
    try oaMalformedPlist().write(to: prefs.appendingPathComponent("com.apple.broken.plist"))
    try oaMalformedPlist().write(to: prefs.appendingPathComponent("loginwindow.plist"))
    try oaMalformedPlist().write(to: prefs.appendingPathComponent(".GlobalPreferences.plist"))
    try oaWritePlist(["ok": 1], to: prefs.appendingPathComponent("dev.app.ok.plist"))
    let outsideBroken = outside.appendingPathComponent("outside.plist")
    try oaMalformedPlist().write(to: outsideBroken)
    try fm.createSymbolicLink(
        at: prefs.appendingPathComponent("linked.plist"),
        withDestinationURL: outsideBroken
    )

    try oaWritePlist(["ok": true], to: byHost.appendingPathComponent("valid.byhost.plist"))
    try oaMalformedPlist().write(to: byHost.appendingPathComponent("broken.byhost.plist"))
    try oaMalformedPlist().write(to: byHost.appendingPathComponent("loginwindow.plist"))

    let report = BrokenPreferenceAudit.scan(root: root)
    #expect(report.scanned == 6)
    #expect(report.candidates.map(\.path) == [
        "Library/Preferences/ByHost/broken.byhost.plist",
        "Library/Preferences/ByHost/loginwindow.plist",
        "Library/Preferences/bar.plist"
    ])
    #expect(report.candidates.allSatisfy { $0.reason == "无法解析" })
    #expect(report.incomplete == ["跳过符号链接：Library/Preferences/linked.plist"])

    let strings = oaAllStrings(report)
    #expect(strings.allSatisfy { !$0.contains("com.apple.broken") })
    #expect(strings.allSatisfy { !$0.contains(".GlobalPreferences") })
    #expect(!report.candidates.contains { $0.path == "Library/Preferences/loginwindow.plist" })
    #expect(!report.candidates.contains { $0.path.contains("outside") })
    #expect(strings.allSatisfy { !$0.contains(root.path) })
    #expect(BrokenPreferenceAudit.note.contains("只读"))
}

@Test func brokenPreferenceAuditSkipsLinksOversizedUnreadableAndHonorsBounds() throws {
    let fm = FileManager.default
    let root = try oaRoot("broken-prefs-limits")
    let outside = try oaRoot("broken-prefs-limits-outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }
    let prefs = try oaDirectory(root, "Library/Preferences")

    try oaWritePlist(["ok": true], to: prefs.appendingPathComponent("ok.plist"))
    var oversized = Data("not a plist".utf8)
    oversized.append(Data(repeating: 0x41, count: 1024 * 1024 + 16))
    try oversized.write(to: prefs.appendingPathComponent("big.plist"))
    let unreadable = prefs.appendingPathComponent("unreadable.plist")
    try oaMalformedPlist().write(to: unreadable)
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable.path)
    let outsideByHost = try oaDirectory(outside, "ByHost")
    try fm.createSymbolicLink(
        at: root.appendingPathComponent("Library/Preferences/ByHost"),
        withDestinationURL: outsideByHost
    )
    defer { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadable.path) }

    let report = BrokenPreferenceAudit.scan(root: root)
    #expect(report.scanned == 1)
    #expect(report.candidates.isEmpty)
    #expect(report.incomplete.contains("偏好文件超过读取上限：Library/Preferences/big.plist"))
    #expect(report.incomplete.contains("无法读取偏好文件：Library/Preferences/unreadable.plist"))
    #expect(report.incomplete.contains("跳过符号链接或非目录：Library/Preferences/ByHost"))

    try oaWritePlist(["ok": 2], to: prefs.appendingPathComponent("ok2.plist"))
    let limited = BrokenPreferenceAudit.scan(root: root, entryLimit: 1)
    #expect(limited.scanned <= 1)
    #expect(limited.incomplete.contains { $0.contains("达到条目上限（1）") })

    let zero = BrokenPreferenceAudit.scan(root: root, deadlineSeconds: 0)
    #expect(zero.scanned == 0)
    #expect(zero.incomplete.contains { $0.contains("超过时间预算") })

    let missingRoot = try oaRoot("broken-prefs-missing")
    defer { try? fm.removeItem(at: missingRoot) }
    let missing = BrokenPreferenceAudit.scan(root: missingRoot)
    #expect(missing == BrokenPreferenceAudit.Report(scanned: 0, candidates: [], incomplete: []))
}

// MARK: - F154 共享文件列表

@Test func sharedFileListAuditFindsMalformedListsAndSkipsRecentDocuments() throws {
    let fm = FileManager.default
    let root = try oaRoot("sfl-basic")
    let outside = try oaRoot("sfl-outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }
    let base = "Library/Application Support/com.apple.sharedfilelist"
    let sfl = try oaDirectory(root, base)
    try oaWritePlist(["ok": true], to: sfl.appendingPathComponent("a.sfl3"))
    try oaMalformedPlist().write(to: sfl.appendingPathComponent("b.sfl2"))
    let sub = try oaDirectory(root, base + "/sub")
    try oaMalformedPlist().write(to: sub.appendingPathComponent("c.sfl4"))
    let recent = try oaDirectory(root, base + "/ApplicationRecentDocuments")
    try oaMalformedPlist().write(to: recent.appendingPathComponent("recent.sfl3"))
    try Data("ignored".utf8).write(to: sfl.appendingPathComponent("d.txt"))
    let outsideBroken = outside.appendingPathComponent("outside.sfl3")
    try oaMalformedPlist().write(to: outsideBroken)
    try fm.createSymbolicLink(
        at: sfl.appendingPathComponent("link.sfl3"),
        withDestinationURL: outsideBroken
    )

    let report = SharedFileListAudit.scan(root: root)
    #expect(report.scanned == 3)
    #expect(report.candidates.map(\.path) == [
        base + "/b.sfl2",
        base + "/sub/c.sfl4"
    ])
    #expect(report.candidates.allSatisfy { $0.reason == "无法解析" })
    #expect(report.incomplete == ["跳过符号链接：\(base)/link.sfl3"])

    let strings = oaAllStrings(report)
    #expect(strings.allSatisfy { !$0.contains("recent") })
    #expect(strings.allSatisfy { !$0.contains("outside") })
    #expect(strings.allSatisfy { !$0.contains(root.path) })
    #expect(SharedFileListAudit.note.contains("只读"))
}

@Test func sharedFileListAuditHandlesLinksDepthOversizedAndLimits() throws {
    let fm = FileManager.default
    let root = try oaRoot("sfl-limits")
    let outside = try oaRoot("sfl-limits-outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }
    let base = "Library/Application Support/com.apple.sharedfilelist"

    let missingRoot = try oaRoot("sfl-missing")
    defer { try? fm.removeItem(at: missingRoot) }
    let missing = SharedFileListAudit.scan(root: missingRoot)
    #expect(missing == SharedFileListAudit.Report(scanned: 0, candidates: [], incomplete: []))

    let linkedRoot = try oaRoot("sfl-linked-root")
    defer { try? fm.removeItem(at: linkedRoot) }
    let outsideSfl = try oaDirectory(outside, "sharedfilelist")
    try oaMalformedPlist().write(to: outsideSfl.appendingPathComponent("x.sfl3"))
    try oaDirectory(linkedRoot, "Library/Application Support")
    try fm.createSymbolicLink(
        at: linkedRoot.appendingPathComponent(base),
        withDestinationURL: outsideSfl
    )
    let linked = SharedFileListAudit.scan(root: linkedRoot)
    #expect(linked.scanned == 0)
    #expect(linked.candidates.isEmpty)
    #expect(linked.incomplete == ["\(base)：符号链接或非目录，未检查"])

    // 链接子目录不跟随、深度上限、超大文件。
    let sfl = try oaDirectory(root, base)
    let outsideSub = try oaDirectory(outside, "sub")
    try oaMalformedPlist().write(to: outsideSub.appendingPathComponent("deep.sfl3"))
    try fm.createSymbolicLink(at: sfl.appendingPathComponent("sub"), withDestinationURL: outsideSub)
    let sflNoFollow = SharedFileListAudit.scan(root: root)
    #expect(sflNoFollow.scanned == 0)
    #expect(sflNoFollow.candidates.isEmpty)

    try fm.removeItem(at: sfl.appendingPathComponent("sub"))
    let realSub = try oaDirectory(root, base + "/sub")
    try oaMalformedPlist().write(to: realSub.appendingPathComponent("deep.sfl3"))
    let depthLimited = SharedFileListAudit.scan(root: root, maxDepth: 0)
    #expect(depthLimited.scanned == 0)
    #expect(depthLimited.candidates.isEmpty)
    #expect(depthLimited.incomplete.contains { $0.contains("超过目录深度上限（0）") })

    var oversized = Data("not a plist".utf8)
    oversized.append(Data(repeating: 0x41, count: 1024 * 1024 + 16))
    try oversized.write(to: sfl.appendingPathComponent("big.sfl3"))
    let oversizedReport = SharedFileListAudit.scan(root: root, maxDepth: 2)
    #expect(oversizedReport.scanned == 1)
    #expect(oversizedReport.incomplete.contains { $0.contains("列表文件超过读取上限：\(base)/big.sfl3") })

    try oaWritePlist(["ok": true], to: sfl.appendingPathComponent("ok.sfl3"))
    let limited = SharedFileListAudit.scan(root: root, entryLimit: 1, maxDepth: 2)
    #expect(limited.scanned <= 1)
    #expect(limited.incomplete.contains { $0.contains("达到条目上限（1）") })

    let zero = SharedFileListAudit.scan(root: root, deadlineSeconds: 0)
    #expect(zero.scanned == 0)
    #expect(zero.incomplete.contains { $0.contains("超过时间预算") })
}
