import Darwin
import Foundation
import Testing
@testable import ResourceCore

// F147 / F148 / F156 · 系统优化只读检查续作。所有用例只在临时夹具目录中运行，
// 不访问真实 HOME、LaunchServices 注册、通知数据库或邮件/信息/Safari 数据库，
// 不执行真实 sqlite3 或 hdiutil，也不修改任何文件。

private func ogRoot(_ label: String) throws -> URL {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("optimize-registration-\(label)-\(UUID())", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    return root
}

@discardableResult
private func ogDirectory(_ root: URL, _ relative: String) throws -> URL {
    let url = root.appendingPathComponent(relative, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func ogWritePlist(_ object: Any, to url: URL) throws {
    let data = try PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)
    try data.write(to: url)
}

private func ogMalformedPlist() -> Data {
    Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict><key>broken</key><string>unterminated".utf8)
}

private func ogBundle(_ root: URL, _ relative: String, bundleID: String) throws {
    let contents = try ogDirectory(root, relative + "/Contents")
    try ogWritePlist(
        ["CFBundleIdentifier": bundleID, "CFBundleShortVersionString": "1.0"],
        to: contents.appendingPathComponent("Info.plist")
    )
}

private func ogAllStrings(_ value: Any) -> [String] {
    if let string = value as? String { return [string] }
    let mirror = Mirror(reflecting: value)
    switch mirror.displayStyle {
    case .optional:
        guard let child = mirror.children.first else { return [] }
        return ogAllStrings(child.value)
    case .collection, .set, .struct, .class, .tuple, .enum:
        return mirror.children.flatMap { ogAllStrings($0.value) }
    default:
        return []
    }
}

private func ogSQLiteHeader(pageSize: Int, pageCount: UInt32, freelist: UInt32) -> Data {
    var bytes = [UInt8](repeating: 0, count: 100)
    let magic: [UInt8] = [
        0x53, 0x51, 0x4C, 0x69, 0x74, 0x65, 0x20, 0x66,
        0x6F, 0x72, 0x6D, 0x61, 0x74, 0x20, 0x33, 0x00
    ]
    for index in 0..<16 { bytes[index] = magic[index] }
    let raw: UInt16 = pageSize == 65536 ? 1 : UInt16(pageSize)
    bytes[16] = UInt8((raw >> 8) & 0xFF)
    bytes[17] = UInt8(raw & 0xFF)
    bytes[28] = UInt8((pageCount >> 24) & 0xFF)
    bytes[29] = UInt8((pageCount >> 16) & 0xFF)
    bytes[30] = UInt8((pageCount >> 8) & 0xFF)
    bytes[31] = UInt8(pageCount & 0xFF)
    bytes[32] = UInt8((freelist >> 24) & 0xFF)
    bytes[33] = UInt8((freelist >> 16) & 0xFF)
    bytes[34] = UInt8((freelist >> 8) & 0xFF)
    bytes[35] = UInt8(freelist & 0xFF)
    return Data(bytes)
}

private actor OGRunnerRecorder {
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

    func count() -> Int { calls.count }

    func first() -> Call? { calls.first }
}

private enum OGStubError: Error, Sendable {
    case failed
}

// MARK: - F147 打开方式注册

@Test func openWithRegistrationAuditFlagsMissingAppRolesAndKeepsAppleAndValidApps() throws {
    let fm = FileManager.default
    let root = try ogRoot("openwith-basic")
    defer { try? fm.removeItem(at: root) }
    let prefDir = try ogDirectory(root, "Library/Preferences/com.apple.LaunchServices")
    let plistURL = prefDir.appendingPathComponent("com.apple.launchservices.secure.plist")
    let handlers: [[String: Any]] = [
        ["LSHandlerContentType": "public.shell-script", "LSHandlerRoleAll": "com.example.gone"],
        ["LSHandlerURLScheme": "demo", "LSHandlerRoleAll": "com.example.gone"],
        ["LSHandlerContentType": "public.plain-text", "LSHandlerRoleAll": "com.example.installed"],
        ["LSHandlerContentType": "public.html", "LSHandlerRoleAll": "com.apple.Safari"],
        ["LSHandlerContentType": "public.data", "LSHandlerRoleViewer": "com.example.viewerGone"],
        ["LSHandlerContentType": "public.folder", "LSHandlerRoleAll": "Viewer"],
        ["LSHandlerContentType": "public.x"]
    ]
    try ogWritePlist(["LSHandlers": handlers], to: plistURL)
    let originalBytes = try Data(contentsOf: plistURL)

    let apps = try ogDirectory(root, "Applications")
    try ogBundle(root, "Applications/Installed.app", bundleID: "com.example.installed")
    let missingRoot = root.appendingPathComponent("MissingApps", isDirectory: true)

    let report = OpenWithRegistrationAudit.scan(
        root: root,
        appRoots: [apps, missingRoot]
    )
    #expect(report.available)
    #expect(report.reason == nil)
    #expect(report.checkedHandlers == 7)
    #expect(report.keptHandlers == 4)
    #expect(report.candidates.map(\.bundleID) == ["com.example.gone", "com.example.viewerGone"])
    #expect(report.candidates[0].handlerKeys == ["public.shell-script", "demo"])
    #expect(report.candidates[1].handlerKeys == ["public.data"])
    #expect(report.appScanIncomplete == false)
    #expect(report.incomplete.isEmpty)
    #expect(try Data(contentsOf: plistURL) == originalBytes)

    let strings = ogAllStrings(report)
    #expect(strings.allSatisfy { !$0.contains(root.path) })
    #expect(OpenWithRegistrationAudit.note.contains("只读"))
}

@Test func openWithRegistrationAuditHandlesCorruptLinkedPreferencesAndIncompleteAppScan() throws {
    let fm = FileManager.default
    let root = try ogRoot("openwith-invalid")
    let outside = try ogRoot("openwith-outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }
    let prefDir = try ogDirectory(root, "Library/Preferences/com.apple.LaunchServices")
    let plistURL = prefDir.appendingPathComponent("com.apple.launchservices.secure.plist")

    let missing = OpenWithRegistrationAudit.scan(root: root, appRoots: [])
    #expect(missing.available)
    #expect(missing.checkedHandlers == 0)
    #expect(missing.keptHandlers == 0)
    #expect(missing.candidates.isEmpty)
    #expect(missing.incomplete.isEmpty)

    try ogMalformedPlist().write(to: plistURL)
    let corrupt = OpenWithRegistrationAudit.scan(root: root, appRoots: [])
    #expect(corrupt.available == false)
    #expect(corrupt.reason == "打开方式注册文件无法解析")

    try ogWritePlist(["LSHandlers": "not-an-array"], to: plistURL)
    let wrongType = OpenWithRegistrationAudit.scan(root: root, appRoots: [])
    #expect(wrongType.available == false)
    #expect(wrongType.reason == "打开方式注册列表格式异常")

    let outsidePlist = outside.appendingPathComponent("secure.plist")
    try ogWritePlist([
        "LSHandlers": [["LSHandlerContentType": "public.data", "LSHandlerRoleAll": "com.example.outside"]]
    ], to: outsidePlist)
    try fm.removeItem(at: plistURL)
    try fm.createSymbolicLink(at: plistURL, withDestinationURL: outsidePlist)
    let linked = OpenWithRegistrationAudit.scan(root: root, appRoots: [])
    #expect(linked.available == false)
    #expect(linked.reason?.contains("符号链接") == true)
    #expect(linked.candidates.isEmpty)

    try fm.removeItem(at: plistURL)
    try ogWritePlist([
        "LSHandlers": [
            ["LSHandlerContentType": "public.data", "LSHandlerRoleAll": "com.example.gone"],
            ["LSHandlerRoleAll": NSNumber(value: 42), "LSHandlerContentType": "public.num"]
        ]
    ], to: plistURL)
    let apps = try ogDirectory(root, "Applications")
    try Data("dummy".utf8).write(to: apps.appendingPathComponent("dummy.txt"))
    let limited = OpenWithRegistrationAudit.scan(root: root, appRoots: [apps], entryLimit: 0)
    #expect(limited.available)
    #expect(limited.appScanIncomplete)
    #expect(limited.candidates.isEmpty)
    #expect(limited.checkedHandlers == 2)
    #expect(limited.keptHandlers == 2)
    #expect(limited.incomplete.contains { $0.contains("条目上限（0）") })

    let linkedRoot = root.appendingPathComponent("LinkedApps", isDirectory: true)
    let outsideApps = try ogDirectory(outside, "Apps")
    try ogBundle(outside, "Apps/Installed.app", bundleID: "com.example.gone")
    try fm.createSymbolicLink(at: linkedRoot, withDestinationURL: outsideApps)
    let linkedApps = OpenWithRegistrationAudit.scan(root: root, appRoots: [linkedRoot])
    #expect(linkedApps.appScanIncomplete)
    #expect(linkedApps.candidates.isEmpty)
    #expect(linkedApps.incomplete.contains { $0.contains("符号链接") })

    let zero = OpenWithRegistrationAudit.scan(root: root, appRoots: [apps], deadlineSeconds: 0)
    #expect(zero.appScanIncomplete)
    #expect(zero.candidates.isEmpty)
    #expect(zero.incomplete.contains { $0.contains("超过时间预算") })
}

// MARK: - F148 30 天前通知记录

@Test func notificationAuditReadsOldRecordCountAndSizeReadOnly() async throws {
    let root = try ogRoot("notification-count")
    defer { try? FileManager.default.removeItem(at: root) }
    let database = root.appendingPathComponent(NotificationHistoryAudit.groupDatabaseRelativePath)
    try FileManager.default.createDirectory(
        at: database.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    let originalBytes = Data("SECRET-NOTIFICATION-DB".utf8)
    try originalBytes.write(to: database)

    let recorder = OGRunnerRecorder()
    let report = await NotificationHistoryAudit.scan(root: root) { executable, arguments, timeout, cap, environment in
        await recorder.append(.init(
            executable: executable.path,
            arguments: arguments,
            timeout: timeout,
            cap: cap,
            environment: environment
        ))
        return BoundedReadCommand.Result(status: 0, stdout: Data("5\n".utf8), stderr: Data())
    }
    #expect(report.state == .available(
        databaseBytes: UInt64(originalBytes.count),
        oldRecordCount: 5,
        overSizeThreshold: false
    ))
    #expect(report.databasePath == NotificationHistoryAudit.groupDatabaseRelativePath)
    #expect(await recorder.count() == 1)
    let call = try #require(await recorder.first())
    #expect(call.executable == "/usr/bin/sqlite3")
    #expect(call.arguments.count == 3)
    #expect(call.arguments[0] == "-readonly")
    #expect(call.arguments[1] == database.standardizedFileURL.path)
    #expect(call.arguments[2].contains("delivered_date"))
    #expect(call.arguments[2].contains("-30 days"))
    #expect(call.arguments[2].contains("FROM record"))
    #expect(call.timeout <= 2 && call.timeout > 0)
    #expect(call.cap == 64 * 1024)
    #expect(call.environment.isEmpty)
    #expect(try Data(contentsOf: database) == originalBytes)

    let zero = await NotificationHistoryAudit.scan(root: root) { _, _, _, _, _ in
        BoundedReadCommand.Result(status: 0, stdout: Data("0\n".utf8), stderr: Data())
    }
    #expect(zero.state == .available(
        databaseBytes: UInt64(originalBytes.count),
        oldRecordCount: 0,
        overSizeThreshold: false
    ))

    let handle = try FileHandle(forWritingTo: database)
    try handle.truncate(atOffset: UInt64(NotificationHistoryAudit.sizeThresholdBytes))
    try handle.close()
    let large = await NotificationHistoryAudit.scan(root: root) { _, _, _, _, _ in
        BoundedReadCommand.Result(status: 0, stdout: Data("0\n".utf8), stderr: Data())
    }
    #expect(large.state == .available(
        databaseBytes: NotificationHistoryAudit.sizeThresholdBytes,
        oldRecordCount: 0,
        overSizeThreshold: true
    ))
    let strings = ogAllStrings(large)
    #expect(strings.allSatisfy { !$0.contains(root.path) })
    #expect(NotificationHistoryAudit.note.contains("只读"))
}

@Test func notificationAuditSkipsMissingLinkedAndFallsBackToAlternatePath() async throws {
    let fm = FileManager.default
    let root = try ogRoot("notification-paths")
    let outside = try ogRoot("notification-outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }
    let recorder = OGRunnerRecorder()
    let runner: NotificationHistoryAudit.CommandRunner = { executable, arguments, timeout, cap, environment in
        await recorder.append(.init(
            executable: executable.path,
            arguments: arguments,
            timeout: timeout,
            cap: cap,
            environment: environment
        ))
        return BoundedReadCommand.Result(status: 0, stdout: Data("3\n".utf8), stderr: Data())
    }

    let missing = await NotificationHistoryAudit.scan(root: root, runner: runner)
    #expect(missing.state == .databaseMissing)
    #expect(missing.databasePath == NotificationHistoryAudit.groupDatabaseRelativePath)
    #expect(await recorder.count() == 0)

    let alternate = outside.appendingPathComponent("db")
    let alternateBytes = Data(repeating: 1, count: 20)
    try alternateBytes.write(to: alternate)
    let fallback = await NotificationHistoryAudit.scan(
        root: root,
        alternateDatabasePath: alternate,
        runner: runner
    )
    #expect(fallback.state == .available(
        databaseBytes: UInt64(alternateBytes.count),
        oldRecordCount: 3,
        overSizeThreshold: false
    ))
    #expect(fallback.databasePath == NotificationHistoryAudit.alternateDatabaseLabel)
    #expect(await recorder.count() == 1)
    #expect(await recorder.first()?.arguments[1] == alternate.standardizedFileURL.path)

    let groupDB = root.appendingPathComponent(NotificationHistoryAudit.groupDatabaseRelativePath)
    try fm.createDirectory(at: groupDB.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: groupDB, withDestinationURL: alternate)
    let linkedGroup = await NotificationHistoryAudit.scan(
        root: root,
        alternateDatabasePath: alternate,
        runner: runner
    )
    #expect(linkedGroup.state == .unavailable("数据库路径是符号链接或非普通文件，未跟随"))
    #expect(linkedGroup.databasePath == NotificationHistoryAudit.groupDatabaseRelativePath)
    #expect(await recorder.count() == 1)

    try fm.removeItem(at: groupDB)
    try fm.createDirectory(at: groupDB, withIntermediateDirectories: false)
    let directory = await NotificationHistoryAudit.scan(
        root: root,
        alternateDatabasePath: alternate,
        runner: runner
    )
    #expect(directory.state == .unavailable("数据库路径是符号链接或非普通文件，未跟随"))
    #expect(await recorder.count() == 1)

    try fm.removeItem(at: groupDB)
    try Data("placeholder".utf8).write(to: groupDB)
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: groupDB.path)
    let unreadable = await NotificationHistoryAudit.scan(
        root: root,
        alternateDatabasePath: alternate,
        runner: runner
    )
    try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: groupDB.path)
    #expect(unreadable.state == .unavailable("数据库没有读取权限"))
    #expect(await recorder.count() == 1)

    try fm.removeItem(at: groupDB)
    let linkedAltRoot = try ogRoot("notification-linked-alt")
    defer { try? fm.removeItem(at: linkedAltRoot) }
    let linkedAlt = outside.appendingPathComponent("linked-alt")
    try Data("placeholder".utf8).write(to: linkedAlt)
    let altLink = outside.appendingPathComponent("alt-link")
    try fm.createSymbolicLink(at: altLink, withDestinationURL: linkedAlt)
    let linkedAlternate = await NotificationHistoryAudit.scan(
        root: linkedAltRoot,
        alternateDatabasePath: altLink,
        runner: runner
    )
    #expect(linkedAlternate.state == .unavailable("数据库路径是符号链接或非普通文件，未跟随"))
    #expect(linkedAlternate.databasePath == NotificationHistoryAudit.alternateDatabaseLabel)
    #expect(await recorder.count() == 1)
}

@Test func notificationAuditMapsRunnerFailuresTimeoutsAndCancellation() async throws {
    let root = try ogRoot("notification-failures")
    defer { try? FileManager.default.removeItem(at: root) }
    let database = root.appendingPathComponent(NotificationHistoryAudit.groupDatabaseRelativePath)
    try FileManager.default.createDirectory(
        at: database.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try Data("placeholder".utf8).write(to: database)

    func stateFor(_ runner: @escaping NotificationHistoryAudit.CommandRunner) async -> NotificationHistoryAudit.State {
        await NotificationHistoryAudit.scan(root: root, runner: runner).state
    }

    #expect(await stateFor { _, _, _, _, _ in throw CLIError.timeout } == .unavailable("检查超时"))
    #expect(await stateFor { _, _, _, _, _ in throw CLIError.tooLarge } == .unavailable("返回结果超出上限"))
    #expect(await stateFor { _, _, _, _, _ in throw OGStubError.failed } == .unavailable("sqlite3 或数据库不可用"))
    #expect(await stateFor { _, _, _, _, _ in throw CancellationError() } == .unavailable("检查已取消"))
    #expect(await stateFor { _, _, _, _, _ in
        BoundedReadCommand.Result(status: 1, stdout: Data("5\n".utf8), stderr: Data())
    } == .unavailable("数据库读取失败"))
    #expect(await stateFor { _, _, _, _, _ in
        BoundedReadCommand.Result(status: 0, stdout: Data("5\n".utf8), stderr: Data("warn".utf8))
    } == .unavailable("数据库读取失败"))
    for bad in ["abc\n", "", "-1\n", "5 6\n", "999999999999999999999999\n"] {
        let result = await stateFor { _, _, _, _, _ in
            BoundedReadCommand.Result(status: 0, stdout: Data(bad.utf8), stderr: Data())
        }
        #expect(result == .unavailable("返回结果无法识别"))
    }

    let recorder = OGRunnerRecorder()
    let zero = await NotificationHistoryAudit.scan(root: root, deadlineSeconds: 0) { executable, arguments, timeout, cap, environment in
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
        return await NotificationHistoryAudit.scan(root: root) { executable, arguments, timeout, cap, environment in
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

// MARK: - F156 数据库可压缩空间

@Test func databaseVacuumAuditClassifiesHealthyCandidateTooLargeAndNotSQLite() throws {
    let root = try ogRoot("dbvacuum-classify")
    defer { try? FileManager.default.removeItem(at: root) }
    let mailData = try ogDirectory(root, "Library/Mail/V10/MailData")
    let mailDB = mailData.appendingPathComponent("Envelope Index")
    try ogSQLiteHeader(pageSize: 4096, pageCount: 100, freelist: 1).write(to: mailDB)
    // -wal 不参与检查。
    try ogSQLiteHeader(pageSize: 4096, pageCount: 100, freelist: 50)
        .write(to: mailData.appendingPathComponent("Envelope Index-wal"))

    let messagesDir = try ogDirectory(root, "Library/Messages")
    let chatDB = messagesDir.appendingPathComponent("chat.db")
    let chatHeader = ogSQLiteHeader(pageSize: 4096, pageCount: 100, freelist: 5)
    try chatHeader.write(to: chatDB)

    let safariDir = try ogDirectory(root, "Library/Safari")
    try Data(repeating: 0, count: 128).write(to: safariDir.appendingPathComponent("History.db"))
    let topSites = safariDir.appendingPathComponent("TopSites.db")
    try ogSQLiteHeader(pageSize: 4096, pageCount: 10, freelist: 1).write(to: topSites)
    let handle = try FileHandle(forWritingTo: topSites)
    try handle.truncate(atOffset: UInt64(DatabaseVacuumAudit.maxDatabaseBytes) + 1024)
    try handle.close()

    let report = DatabaseVacuumAudit.scan(root: root)
    #expect(report.incomplete.isEmpty)
    #expect(report.entries.map(\.path) == [
        "Library/Mail/V10/MailData/Envelope Index",
        "Library/Messages/chat.db",
        "Library/Safari/History.db",
        "Library/Safari/TopSites.db"
    ])
    #expect(report.entries.map(\.label) == [
        "邮件数据库", "信息数据库", "Safari 历史数据库", "Safari 常用网站数据库"
    ])

    let mail = report.entries[0]
    #expect(mail.pageCount == 100)
    #expect(mail.freelistCount == 1)
    #expect(mail.freeBytes == 4096)
    #expect(mail.state == .healthy)

    let chat = report.entries[1]
    #expect(chat.freelistCount == 5)
    #expect(chat.freeBytes == 20480)
    #expect(chat.state == .vacuumCandidate)
    #expect(try Data(contentsOf: chatDB) == chatHeader)

    #expect(report.entries[2].state == .notSQLite)

    let top = report.entries[3]
    #expect(top.fileBytes == UInt64(DatabaseVacuumAudit.maxDatabaseBytes) + 1024)
    #expect(top.state == .tooLarge)

    let strings = ogAllStrings(report)
    #expect(strings.allSatisfy { !$0.contains(root.path) })
    #expect(DatabaseVacuumAudit.note.contains("只读"))
}

@Test func databaseVacuumAuditSkipsLinksUnreadableAndHandlesLimits() throws {
    let fm = FileManager.default
    let root = try ogRoot("dbvacuum-limits")
    let outside = try ogRoot("dbvacuum-outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }
    let outsideMail = try ogDirectory(outside, "Mail/V10/MailData")
    try ogSQLiteHeader(pageSize: 4096, pageCount: 100, freelist: 50)
        .write(to: outsideMail.appendingPathComponent("Envelope Index"))
    try ogDirectory(root, "Library")
    try fm.createSymbolicLink(
        at: root.appendingPathComponent("Library/Mail"),
        withDestinationURL: outside.appendingPathComponent("Mail")
    )

    let messagesDir = try ogDirectory(root, "Library/Messages")
    let outsideDB = outside.appendingPathComponent("chat.db")
    try ogSQLiteHeader(pageSize: 4096, pageCount: 100, freelist: 50).write(to: outsideDB)
    try fm.createSymbolicLink(at: messagesDir.appendingPathComponent("chat.db"), withDestinationURL: outsideDB)

    let safariDir = try ogDirectory(root, "Library/Safari")
    let history = safariDir.appendingPathComponent("History.db")
    try ogSQLiteHeader(pageSize: 4096, pageCount: 100, freelist: 50).write(to: history)
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: history.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: history.path) }

    let report = DatabaseVacuumAudit.scan(root: root)
    #expect(report.entries.count == 1)
    #expect(report.entries[0].path == "Library/Safari/History.db")
    #expect(report.entries[0].state == .unreadable("无法读取"))
    #expect(report.incomplete.contains("跳过符号链接或非目录：Library/Mail"))
    #expect(report.incomplete.contains("跳过符号链接：Library/Messages/chat.db"))
    #expect(report.incomplete.contains("无法读取数据库：Library/Safari/History.db"))
    #expect(!report.entries.contains { $0.path.contains("Envelope Index") })
    #expect(!report.entries.contains { $0.path.contains("Messages") })

    let strings = ogAllStrings(report)
    #expect(strings.allSatisfy { !$0.contains(outside.path) })
    #expect(strings.allSatisfy { !$0.contains(root.path) })

    let limitRoot = try ogRoot("dbvacuum-entrylimit")
    defer { try? fm.removeItem(at: limitRoot) }
    let limitMessages = try ogDirectory(limitRoot, "Library/Messages")
    try ogSQLiteHeader(pageSize: 4096, pageCount: 100, freelist: 1)
        .write(to: limitMessages.appendingPathComponent("chat.db"))
    let limitSafari = try ogDirectory(limitRoot, "Library/Safari")
    try ogSQLiteHeader(pageSize: 4096, pageCount: 100, freelist: 1)
        .write(to: limitSafari.appendingPathComponent("History.db"))
    let limited = DatabaseVacuumAudit.scan(root: limitRoot, entryLimit: 1)
    #expect(limited.entries.count == 1)
    #expect(limited.entries[0].label == "信息数据库")
    #expect(limited.incomplete.contains { $0.contains("达到条目上限（1）") })

    let zero = DatabaseVacuumAudit.scan(root: limitRoot, deadlineSeconds: 0)
    #expect(zero.entries.isEmpty)
    #expect(zero.incomplete.contains { $0.contains("超过时间预算") })
}
