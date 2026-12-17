import Darwin
import Foundation
import Testing
@testable import ResourceCore

// F006 / F007 · 本地清理只读审查。所有用例只操作临时夹具目录，不访问真实 HOME、
// 废纸篓、快照，也不启动真实 tmutil。

private struct LocalCleanupFixtureError: Error {}

private func lcRoot(_ label: String) throws -> URL {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("local-cleanup-\(label)-\(UUID())", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    return root
}

private func lcUserTrash(_ root: URL) -> URL {
    root.appendingPathComponent(".Trash", isDirectory: true)
}

private func lcICloudTrash(_ root: URL) -> URL {
    root
        .appendingPathComponent("Library", isDirectory: true)
        .appendingPathComponent("Mobile Documents", isDirectory: true)
        .appendingPathComponent("com~apple~CloudDocs", isDirectory: true)
        .appendingPathComponent(".Trash", isDirectory: true)
}

private func lcSetModificationDate(_ date: Date, at url: URL, follow: Bool = true) throws {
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
    let flags: Int32 = follow ? 0 : AT_SYMLINK_NOFOLLOW
    let result = times.withUnsafeBufferPointer { buffer in
        utimensat(AT_FDCWD, url.path, buffer.baseAddress, flags)
    }
    guard result == 0 else { throw LocalCleanupFixtureError() }
}

private func lcModificationDate(of url: URL) throws -> Date {
    var status = stat()
    guard lstat(url.path, &status) == 0 else { throw LocalCleanupFixtureError() }
    return Date(
        timeIntervalSince1970:
            TimeInterval(status.st_mtimespec.tv_sec)
            + TimeInterval(status.st_mtimespec.tv_nsec) / 1_000_000_000
    )
}

// MARK: - F006 TrashReviewAudit

@Test func trashReviewCountsNestedEntriesWithoutFollowingLinks() throws {
    let fm = FileManager.default
    let root = try lcRoot("trash-links")
    let outside = try lcRoot("trash-outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }

    // 外部目标：逻辑大小和 mtime 均不得被计入或修改。
    let externalFile = outside.appendingPathComponent("outside.bin")
    let externalFileData = Data(repeating: 0x5A, count: 4096)
    try externalFileData.write(to: externalFile)
    let externalDir = outside.appendingPathComponent("ExternalFolder", isDirectory: true)
    try fm.createDirectory(at: externalDir, withIntermediateDirectories: false)
    let externalFolderData = Data(repeating: 0x33, count: 2048)
    try externalFolderData.write(to: externalDir.appendingPathComponent("big.bin"))
    let externalDate = Date(timeIntervalSince1970: 2_000_000_000)
    try lcSetModificationDate(externalDate, at: externalFile)
    try lcSetModificationDate(externalDate, at: externalDir)

    let trash = lcUserTrash(root)
    let nested = trash.appendingPathComponent("Sub/Deep", isDirectory: true)
    try fm.createDirectory(at: nested, withIntermediateDirectories: true)

    let secretFile = trash.appendingPathComponent("CONFIDENTIAL_TRASH_ITEM.txt")
    try Data("SECRET_TRASH_CONTENT".utf8).write(to: secretFile)
    try Data(repeating: 1, count: 7).write(to: trash.appendingPathComponent(".hidden.bin"))
    try Data(repeating: 2, count: 20).write(to: trash.appendingPathComponent("Sub/mid.bin"))
    try Data(repeating: 3, count: 30).write(to: nested.appendingPathComponent("deep.bin"))

    let fileLink = trash.appendingPathComponent("link-file")
    let dirLink = trash.appendingPathComponent("link-dir")
    let nestedLink = trash.appendingPathComponent("Sub/link-inner")
    try fm.createSymbolicLink(at: fileLink, withDestinationURL: externalFile)
    try fm.createSymbolicLink(at: dirLink, withDestinationURL: externalDir)
    try fm.createSymbolicLink(at: nestedLink, withDestinationURL: externalFile)

    try lcSetModificationDate(Date(timeIntervalSince1970: 1_000), at: secretFile)
    try lcSetModificationDate(Date(timeIntervalSince1970: 2_000), at: trash.appendingPathComponent(".hidden.bin"))
    try lcSetModificationDate(Date(timeIntervalSince1970: 3_000), at: trash.appendingPathComponent("Sub", isDirectory: true))
    try lcSetModificationDate(Date(timeIntervalSince1970: 3_500), at: dirLink, follow: false)
    try lcSetModificationDate(Date(timeIntervalSince1970: 4_000), at: fileLink, follow: false)

    let cloudTrash = lcICloudTrash(root)
    try fm.createDirectory(at: cloudTrash, withIntermediateDirectories: true)
    let cloudFile = cloudTrash.appendingPathComponent("cloud.bin")
    try Data(repeating: 4, count: 42).write(to: cloudFile)
    let cloudFolder = cloudTrash.appendingPathComponent("CloudFolder", isDirectory: true)
    try fm.createDirectory(at: cloudFolder, withIntermediateDirectories: false)
    try lcSetModificationDate(Date(timeIntervalSince1970: 1_500), at: cloudFile)
    try lcSetModificationDate(Date(timeIntervalSince1970: 1_600), at: cloudFolder)

    let report = TrashReviewAudit.scan(root: root)

    #expect(report.sources.map(\.id) == ["user-trash", "icloud-trash"])
    #expect(report.sources.map(\.label) == ["用户废纸篓", "iCloud 云盘废纸篓"])
    #expect(report.sources.map(\.path) == [trash.path, cloudTrash.path])

    let user = try #require(report.sources.first)
    #expect(user.exists)
    // 直属顶层：secret、.hidden、Sub、link-file、link-dir（子目录内容不计数）。
    #expect(user.itemCount == 5)
    // 普通文件递归逻辑大小：20 + 7 + 20 + 30；符号链接目标不计入。
    #expect(user.logicalBytes == 77)
    #expect(user.isPartial)
    #expect(user.lastModified == Date(timeIntervalSince1970: 4_000))

    let cloud = try #require(report.sources.last)
    #expect(cloud.exists)
    #expect(cloud.itemCount == 2)
    #expect(cloud.logicalBytes == 42)
    #expect(!cloud.isPartial)
    #expect(cloud.lastModified == Date(timeIntervalSince1970: 1_600))

    #expect(report.incomplete.count == 1)
    #expect(report.incomplete[0].contains("用户废纸篓"))
    #expect(report.incomplete[0].contains("符号链接"))

    // 隐私：报告与 incomplete 不出现废纸篓内文件名或内容。
    let described = String(describing: report)
    for marker in [
        "CONFIDENTIAL_TRASH_ITEM", "SECRET_TRASH_CONTENT", "link-file", "link-dir",
        "link-inner", "outside.bin", "ExternalFolder", "cloud.bin", "CloudFolder"
    ] {
        #expect(!described.contains(marker))
    }

    // 外部目标与符号链接保持原样，未被修改或替换。
    #expect(try Data(contentsOf: externalFile) == externalFileData)
    #expect(try Data(contentsOf: externalDir.appendingPathComponent("big.bin")) == externalFolderData)
    #expect(try lcModificationDate(of: externalFile) == externalDate)
    #expect(try lcModificationDate(of: externalDir) == externalDate)
    #expect(try fm.destinationOfSymbolicLink(atPath: fileLink.path) == externalFile.path)
    #expect(try fm.destinationOfSymbolicLink(atPath: dirLink.path) == externalDir.path)
    #expect(try fm.destinationOfSymbolicLink(atPath: nestedLink.path) == externalFile.path)
}

@Test func trashReviewDistinguishesMissingAndEmptySources() throws {
    let fm = FileManager.default
    let root = try lcRoot("trash-empty")
    defer { try? fm.removeItem(at: root) }

    let missing = TrashReviewAudit.scan(root: root)
    #expect(missing.incomplete.isEmpty)
    #expect(missing.sources.count == 2)
    for source in missing.sources {
        #expect(!source.exists)
        #expect(source.itemCount == 0)
        #expect(source.logicalBytes == nil)
        #expect(!source.isPartial)
        #expect(source.lastModified == nil)
    }

    // 用户废纸篓存在但为空：与不存在区分。
    let trash = lcUserTrash(root)
    try fm.createDirectory(at: trash, withIntermediateDirectories: false)
    let userEmpty = TrashReviewAudit.scan(root: root)
    #expect(userEmpty.incomplete.isEmpty)
    let user = try #require(userEmpty.sources.first)
    #expect(user.exists)
    #expect(user.itemCount == 0)
    #expect(user.logicalBytes == 0)
    #expect(!user.isPartial)
    #expect(user.lastModified == nil)
    let icloudMissing = try #require(userEmpty.sources.last)
    #expect(!icloudMissing.exists)
    #expect(icloudMissing.logicalBytes == nil)
    #expect(!icloudMissing.isPartial)

    // 仅 iCloud 废纸篓存在且为空。
    try fm.removeItem(at: trash)
    let cloudTrash = lcICloudTrash(root)
    try fm.createDirectory(at: cloudTrash, withIntermediateDirectories: true)
    let cloudEmpty = TrashReviewAudit.scan(root: root)
    #expect(cloudEmpty.incomplete.isEmpty)
    let userMissing = try #require(cloudEmpty.sources.first)
    #expect(!userMissing.exists)
    #expect(userMissing.logicalBytes == nil)
    let cloud = try #require(cloudEmpty.sources.last)
    #expect(cloud.exists)
    #expect(cloud.itemCount == 0)
    #expect(cloud.logicalBytes == 0)
    #expect(!cloud.isPartial)
    #expect(cloud.lastModified == nil)
}

@Test func trashReviewNeverFollowsSourceSymlinksOrNonDirectories() throws {
    let fm = FileManager.default
    let root = try lcRoot("trash-source-links")
    let outside = try lcRoot("trash-source-outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }

    let outsideFile = outside.appendingPathComponent("secret-outside.bin")
    let outsideData = Data(repeating: 9, count: 100)
    try outsideData.write(to: outsideFile)
    let outsideDate = Date(timeIntervalSince1970: 2_000_000_000)
    try lcSetModificationDate(outsideDate, at: outsideFile)

    let trash = lcUserTrash(root)
    try fm.createSymbolicLink(at: trash, withDestinationURL: outside)

    let cloudTrash = lcICloudTrash(root)
    try fm.createDirectory(
        at: cloudTrash.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try Data("not a directory".utf8).write(to: cloudTrash)

    let report = TrashReviewAudit.scan(root: root)
    let user = try #require(report.sources.first)
    #expect(!user.exists)
    #expect(user.isPartial)
    #expect(user.itemCount == 0)
    #expect(user.logicalBytes == nil)
    #expect(user.lastModified == nil)

    let cloud = try #require(report.sources.last)
    #expect(!cloud.exists)
    #expect(cloud.isPartial)
    #expect(cloud.itemCount == 0)
    #expect(cloud.logicalBytes == nil)
    #expect(cloud.lastModified == nil)

    #expect(report.incomplete.count == 2)
    #expect(report.incomplete.contains { $0.contains("用户废纸篓") && $0.contains("符号链接") })
    #expect(report.incomplete.contains { $0.contains("iCloud 云盘废纸篓") && $0.contains("不是目录") })
    #expect(!String(describing: report).contains("secret-outside.bin"))

    // 链接与外部文件未被跟随、替换或修改。
    #expect(try fm.destinationOfSymbolicLink(atPath: trash.path) == outside.path)
    #expect(try Data(contentsOf: outsideFile) == outsideData)
    #expect(try lcModificationDate(of: outsideFile) == outsideDate)
}

@Test func trashReviewBoundsEntryLimitAndDeadlineWithoutCrashing() throws {
    let fm = FileManager.default
    let root = try lcRoot("trash-limits")
    defer { try? fm.removeItem(at: root) }

    let trash = lcUserTrash(root)
    try fm.createDirectory(at: trash, withIntermediateDirectories: false)
    for index in 0..<6 {
        try Data(repeating: 1, count: 10)
            .write(to: trash.appendingPathComponent("item-\(index).bin"))
    }
    try fm.createDirectory(at: lcICloudTrash(root), withIntermediateDirectories: true)

    let limited = TrashReviewAudit.scan(root: root, entryLimit: 2)
    let limitedUser = try #require(limited.sources.first)
    #expect(limitedUser.exists)
    #expect(limitedUser.isPartial)
    #expect(limitedUser.itemCount <= 2)
    #expect((limitedUser.logicalBytes ?? 0) <= 20)
    #expect(limited.incomplete.contains { $0.contains("用户废纸篓") && $0.contains("条目上限") })
    let limitedCloud = try #require(limited.sources.last)
    #expect(limitedCloud.exists)
    #expect(limitedCloud.itemCount == 0)
    #expect(!limitedCloud.isPartial)

    let zeroEntry = TrashReviewAudit.scan(root: root, entryLimit: 0)
    let zeroUser = try #require(zeroEntry.sources.first)
    #expect(zeroUser.exists)
    #expect(zeroUser.isPartial)
    #expect(zeroUser.itemCount == 0)
    #expect(zeroUser.logicalBytes == 0)
    #expect(zeroEntry.incomplete.contains { $0.contains("条目上限（0）") })

    let expired = TrashReviewAudit.scan(root: root, deadlineSeconds: 0)
    for source in expired.sources {
        #expect(source.exists)
        #expect(source.isPartial)
        #expect(source.itemCount == 0)
        #expect(source.logicalBytes == 0)
    }
    #expect(expired.incomplete.contains { $0.contains("用户废纸篓") && $0.contains("时间预算") })
    #expect(expired.incomplete.contains { $0.contains("iCloud 云盘废纸篓") && $0.contains("时间预算") })
}

@Test func trashReviewUsesMetadataLogicalSizeWithoutReadingContent() throws {
    let fm = FileManager.default
    let root = try lcRoot("trash-sparse")
    defer { try? fm.removeItem(at: root) }

    let trash = lcUserTrash(root)
    try fm.createDirectory(at: trash, withIntermediateDirectories: false)
    let sparse = trash.appendingPathComponent("sparse.bin")
    try Data().write(to: sparse)
    let handle = try FileHandle(forWritingTo: sparse)
    defer { try? handle.close() }
    let expectedBytes: UInt64 = 4_294_967_296
    try handle.truncate(atOffset: expectedBytes)

    let report = TrashReviewAudit.scan(root: root)
    let user = try #require(report.sources.first)
    #expect(user.exists)
    #expect(user.itemCount == 1)
    #expect(user.logicalBytes == expectedBytes)
    #expect(!user.isPartial)
    #expect(user.lastModified != nil)
    #expect(report.incomplete.isEmpty)
}

@Test func trashReviewMarksUnreadableEntriesSpecialFilesAndUnreadableRootPartial() throws {
    let fm = FileManager.default
    let root = try lcRoot("trash-unreadable")
    let blockedRoot = try lcRoot("trash-blocked-root")
    defer {
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: blockedRoot.path)
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: blockedRoot)
    }

    let trash = lcUserTrash(root)
    try fm.createDirectory(at: trash, withIntermediateDirectories: false)
    try Data(repeating: 1, count: 11).write(to: trash.appendingPathComponent("readable.bin"))

    let blockedDir = trash.appendingPathComponent("BlockedFolder", isDirectory: true)
    try fm.createDirectory(at: blockedDir, withIntermediateDirectories: false)
    try Data(repeating: 2, count: 100)
        .write(to: blockedDir.appendingPathComponent("hidden-inside.bin"))
    let blockedFile = trash.appendingPathComponent("BlockedFile.bin")
    try Data(repeating: 3, count: 5).write(to: blockedFile)
    let pipe = trash.appendingPathComponent("named-pipe")
    guard mkfifo(pipe.path, 0o600) == 0 else { throw LocalCleanupFixtureError() }

    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: blockedDir.path)
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: blockedFile.path)

    let report = TrashReviewAudit.scan(root: root)
    let user = try #require(report.sources.first)
    #expect(user.exists)
    #expect(user.itemCount == 4)
    // 可读普通文件 11；不可读目录/不可读文件/命名管道均不贡献大小。
    #expect(user.logicalBytes == 11)
    #expect(user.isPartial)
    #expect(report.incomplete.contains { $0.contains("用户废纸篓") && $0.contains("无法读取") })
    #expect(report.incomplete.contains { $0.contains("用户废纸篓") && $0.contains("特殊文件") })

    let described = String(describing: report)
    for marker in ["BlockedFolder", "BlockedFile", "named-pipe", "hidden-inside.bin", "readable.bin"] {
        #expect(!described.contains(marker))
    }

    // 不可读的废纸篓根目录：exists=true、isPartial=true、大小未知（nil）。
    let blockedTrash = lcUserTrash(blockedRoot)
    try fm.createDirectory(at: blockedTrash, withIntermediateDirectories: false)
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: blockedTrash.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: blockedTrash.path) }

    let blockedReport = TrashReviewAudit.scan(root: blockedRoot)
    let blockedUser = try #require(blockedReport.sources.first)
    #expect(blockedUser.exists)
    #expect(blockedUser.isPartial)
    #expect(blockedUser.itemCount == 0)
    #expect(blockedUser.logicalBytes == nil)
    #expect(blockedUser.lastModified == nil)
    #expect(blockedReport.incomplete.contains { $0.contains("用户废纸篓") && $0.contains("无法读取目录") })
    let blockedCloud = try #require(blockedReport.sources.last)
    #expect(!blockedCloud.exists)
    #expect(!blockedCloud.isPartial)
}

// MARK: - F007 LocalSnapshotAudit

private func lcGregorianUTC() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    if let utc = TimeZone(secondsFromGMT: 0) {
        calendar.timeZone = utc
    }
    return calendar
}

private func lcGregorianShanghai() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    if let zone = TimeZone(identifier: "Asia/Shanghai") {
        calendar.timeZone = zone
    }
    return calendar
}

private func lcDate(
    year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int, calendar: Calendar
) -> Date? {
    var components = DateComponents()
    components.calendar = calendar
    components.timeZone = calendar.timeZone
    components.year = year
    components.month = month
    components.day = day
    components.hour = hour
    components.minute = minute
    components.second = second
    return calendar.date(from: components)
}

@Test func snapshotParseTypicalOutputSortsByDateDescendingAndDeduplicates() throws {
    let output = """
    Snapshots for disk /:

      com.apple.TimeMachine.2026-12-17-180000.local  
    com.apple.TimeMachine.2026-12-16-120000.local
    com.apple.TimeMachine.2026-12-17-180000.local
    com.apple.TimeMachine.manual-preview.local
    com.apple.TimeMachine.2026-13-40-250000.local
    """

    let report = LocalSnapshotAudit.parse(output)
    #expect(report.isAvailable)
    #expect(report.message == nil)
    #expect(report.snapshots.map(\.name) == [
        "com.apple.TimeMachine.2026-12-17-180000.local",
        "com.apple.TimeMachine.2026-12-16-120000.local",
        "com.apple.TimeMachine.2026-13-40-250000.local",
        "com.apple.TimeMachine.manual-preview.local"
    ])
    #expect(report.snapshots.allSatisfy { $0.id == $0.name })

    let utc = lcGregorianUTC()
    let expectedNewest = try #require(lcDate(
        year: 2026, month: 12, day: 17, hour: 18, minute: 0, second: 0, calendar: utc
    ))
    let expectedOlder = try #require(lcDate(
        year: 2026, month: 12, day: 16, hour: 12, minute: 0, second: 0, calendar: utc
    ))
    #expect(report.snapshots[0].date == expectedNewest)
    #expect(report.snapshots[1].date == expectedOlder)
    // 非法日期与不带日期的名字仍列出，但 date 为 nil。
    #expect(report.snapshots[2].date == nil)
    #expect(report.snapshots[3].date == nil)
}

@Test func snapshotParseRespectsInjectedCalendarTimeZone() throws {
    let line = "Snapshots for disk /:\ncom.apple.TimeMachine.2026-12-17-180000.local\n"
    let utc = lcGregorianUTC()
    let shanghai = lcGregorianShanghai()
    let utcReport = LocalSnapshotAudit.parse(line, calendar: utc)
    let shanghaiReport = LocalSnapshotAudit.parse(line, calendar: shanghai)

    #expect(utcReport.isAvailable && shanghaiReport.isAvailable)
    let utcDate = try #require(utcReport.snapshots.first?.date)
    let shanghaiDate = try #require(shanghaiReport.snapshots.first?.date)
    let expectedUTC = try #require(lcDate(
        year: 2026, month: 12, day: 17, hour: 18, minute: 0, second: 0, calendar: utc
    ))
    let expectedShanghaiAsUTC = try #require(lcDate(
        year: 2026, month: 12, day: 17, hour: 10, minute: 0, second: 0, calendar: utc
    ))
    #expect(utcDate == expectedUTC)
    #expect(shanghaiDate == expectedShanghaiAsUTC)
    #expect(utcDate.timeIntervalSince(shanghaiDate) == 8 * 3600)

    // 默认不传 calendar 时按 UTC 字面时间解析，不推断本机时区。
    let defaultReport = LocalSnapshotAudit.parse(line)
    #expect(defaultReport.snapshots.first?.date == expectedUTC)

    // 非法日期（2 月 30 日）不滚动归一化。
    let invalid = LocalSnapshotAudit.parse(
        "Snapshots for disk /:\ncom.apple.TimeMachine.2026-02-30-120000.local\n",
        calendar: utc
    )
    #expect(invalid.isAvailable)
    #expect(invalid.snapshots.count == 1)
    #expect(invalid.snapshots[0].date == nil)
}

@Test func snapshotParseHeaderOnlyAndNoSnapshotsNoticeAreAvailableEmpty() {
    let headerOnly = LocalSnapshotAudit.parse("  Snapshots for disk /:  \n\n")
    #expect(headerOnly.isAvailable)
    #expect(headerOnly.snapshots.isEmpty)
    #expect(headerOnly.message?.contains("未发现") == true)

    let notice = LocalSnapshotAudit.parse("Snapshots for disk /:\nNo local snapshots.\n")
    #expect(notice.isAvailable)
    #expect(notice.snapshots.isEmpty)
    #expect(notice.message?.contains("未发现") == true)

    let headerlessNotice = LocalSnapshotAudit.parse("No local snapshots\n")
    #expect(headerlessNotice.isAvailable)
    #expect(headerlessNotice.snapshots.isEmpty)
    #expect(headerlessNotice.message?.contains("未发现") == true)
}

@Test func snapshotParseAcceptsHeaderlessSnapshotLines() throws {
    let report = LocalSnapshotAudit.parse(
        "com.apple.TimeMachine.2026-12-16-120000.local\ncom.apple.TimeMachine.2026-12-17-180000.local\n"
    )
    #expect(report.isAvailable)
    #expect(report.message == nil)
    #expect(report.snapshots.map(\.name) == [
        "com.apple.TimeMachine.2026-12-17-180000.local",
        "com.apple.TimeMachine.2026-12-16-120000.local"
    ])
    let utc = lcGregorianUTC()
    let expected = try #require(lcDate(
        year: 2026, month: 12, day: 17, hour: 18, minute: 0, second: 0, calendar: utc
    ))
    #expect(report.snapshots.first?.date == expected)
}

@Test func snapshotParseRejectsEmptyErrorAndUnexpectedHeaderOutputs() {
    let rejected = [
        "",
        "  \n\t\n",
        "zsh: command not found: tmutil",
        "tmutil: listlocalsnapshots: Operation not permitted",
        "Usage: tmutil listlocalsnapshots <mountpoint>",
        "Error: something went wrong",
        "Snapshots for disk /Volumes/Backup:\ncom.apple.TimeMachine.2026-12-17-180000.local\n",
        "Snapshots for disk /:\nSnapshots for disk /:\ncom.apple.TimeMachine.2026-12-17-180000.local\n",
        "Snapshots for disk /:\nUnexpected line here\n",
        "Snapshots for disk /:\ntmutil: error: failed\n"
    ]
    for output in rejected {
        let report = LocalSnapshotAudit.parse(output)
        #expect(!report.isAvailable, "output should be unavailable: \(output)")
        #expect(report.snapshots.isEmpty)
        #expect(report.message?.isEmpty == false)
    }

    let unexpectedHeader = LocalSnapshotAudit.parse(
        "Snapshots for disk /Volumes/Backup:\ncom.apple.TimeMachine.2026-12-17-180000.local\n"
    )
    #expect(unexpectedHeader.message?.contains("磁盘标识") == true)

    let empty = LocalSnapshotAudit.parse("")
    #expect(empty.message?.contains("空") == true)
}

private struct SnapshotCommandCall: Sendable {
    let file: String
    let arguments: [String]
    let timeout: TimeInterval
    let cap: UInt64
}

private actor SnapshotCommandRecorder {
    private var calls: [SnapshotCommandCall] = []

    func record(_ call: SnapshotCommandCall) {
        calls.append(call)
    }

    func recorded() -> [SnapshotCommandCall] {
        calls
    }
}

@Test func snapshotLocalUsesOnlyReadOnlyCommandAndMapsSuccess() async {
    let recorder = SnapshotCommandRecorder()
    let stdout = """
    Snapshots for disk /:
    com.apple.TimeMachine.2026-12-17-180000.local
    com.apple.TimeMachine.2026-12-16-120000.local
    """
    let report = await LocalSnapshotAudit.local(deadlineSeconds: 3) { file, arguments, timeout, cap in
        await recorder.record(SnapshotCommandCall(
            file: file.path, arguments: arguments, timeout: timeout, cap: cap
        ))
        return BoundedReadCommand.Result(
            status: 0,
            stdout: Data(stdout.utf8),
            stderr: Data()
        )
    }

    let calls = await recorder.recorded()
    #expect(calls.count == 1)
    #expect(calls.first?.file == "/usr/bin/tmutil")
    #expect(calls.first?.arguments == ["listlocalsnapshots", "/"])
    #expect(calls.first?.timeout == 2.5)
    #expect(calls.first?.cap == 64 * 1024)

    #expect(report == LocalSnapshotAudit.parse(stdout))
    #expect(report.isAvailable)
    #expect(report.snapshots.count == 2)
}

@Test func snapshotLocalClampsTimeoutAndHandlesZeroBudget() async {
    let recorder = SnapshotCommandRecorder()
    let report = await LocalSnapshotAudit.local(deadlineSeconds: 30) { _, arguments, timeout, cap in
        await recorder.record(SnapshotCommandCall(
            file: "/usr/bin/tmutil", arguments: arguments, timeout: timeout, cap: cap
        ))
        return BoundedReadCommand.Result(
            status: 0,
            stdout: Data("Snapshots for disk /:\n".utf8),
            stderr: Data()
        )
    }
    let calls = await recorder.recorded()
    #expect(calls.first?.timeout == 2.5)
    #expect(report.isAvailable)
    #expect(report.snapshots.isEmpty)

    let zeroRecorder = SnapshotCommandRecorder()
    let zero = await LocalSnapshotAudit.local(deadlineSeconds: 0) { _, arguments, timeout, cap in
        await zeroRecorder.record(SnapshotCommandCall(
            file: "/usr/bin/tmutil", arguments: arguments, timeout: timeout, cap: cap
        ))
        return BoundedReadCommand.Result(
            status: 0,
            stdout: Data("Snapshots for disk /:\n".utf8),
            stderr: Data()
        )
    }
    let zeroCalls = await zeroRecorder.recorded()
    #expect(zeroCalls.isEmpty)
    #expect(!zero.isAvailable)
    #expect(zero.snapshots.isEmpty)
    #expect(zero.message?.contains("超时") == true)
}

@Test func snapshotLocalMapsRunnerFailuresToUnavailableReports() async {
    let snapshotText = "Snapshots for disk /:\ncom.apple.TimeMachine.2026-12-17-180000.local\n"

    let nonZero = await LocalSnapshotAudit.local(deadlineSeconds: 3) { _, _, _, _ in
        BoundedReadCommand.Result(status: 1, stdout: Data(snapshotText.utf8), stderr: Data())
    }
    #expect(!nonZero.isAvailable)
    #expect(nonZero.snapshots.isEmpty)
    #expect(nonZero.message?.contains("1") == true)

    let stderr = await LocalSnapshotAudit.local(deadlineSeconds: 3) { _, _, _, _ in
        BoundedReadCommand.Result(
            status: 0, stdout: Data(snapshotText.utf8), stderr: Data("warning".utf8)
        )
    }
    #expect(!stderr.isAvailable)
    #expect(stderr.snapshots.isEmpty)
    #expect(stderr.message?.isEmpty == false)

    let emptyOutput = await LocalSnapshotAudit.local(deadlineSeconds: 3) { _, _, _, _ in
        BoundedReadCommand.Result(status: 0, stdout: Data(), stderr: Data())
    }
    #expect(!emptyOutput.isAvailable)
    #expect(emptyOutput.snapshots.isEmpty)
    #expect(emptyOutput.message?.isEmpty == false)

    let invalidUTF8 = await LocalSnapshotAudit.local(deadlineSeconds: 3) { _, _, _, _ in
        BoundedReadCommand.Result(status: 0, stdout: Data([0xFF, 0xFE]), stderr: Data())
    }
    #expect(!invalidUTF8.isAvailable)
    #expect(invalidUTF8.snapshots.isEmpty)

    let timeout = await LocalSnapshotAudit.local(deadlineSeconds: 3) { _, _, _, _ in
        throw CLIError.timeout
    }
    #expect(!timeout.isAvailable)
    #expect(timeout.message?.contains("超时") == true)

    let tooLarge = await LocalSnapshotAudit.local(deadlineSeconds: 3) { _, _, _, _ in
        throw CLIError.tooLarge
    }
    #expect(!tooLarge.isAvailable)
    #expect(tooLarge.message?.contains("上限") == true)

    let failed = await LocalSnapshotAudit.local(deadlineSeconds: 3) { _, _, _, _ in
        throw CLIError.failed(2)
    }
    #expect(!failed.isAvailable)
    #expect(failed.message?.contains("2") == true)

    let cancelled = await LocalSnapshotAudit.local(deadlineSeconds: 3) { _, _, _, _ in
        throw CancellationError()
    }
    #expect(!cancelled.isAvailable)
    #expect(cancelled.message?.contains("取消") == true)
}

@Test func snapshotLocalCancellationPropagatesIntoRunner() async {
    let task = Task {
        await LocalSnapshotAudit.local(deadlineSeconds: 3) { _, _, _, _ in
            try await Task.sleep(for: .seconds(5))
            return BoundedReadCommand.Result(status: 0, stdout: Data(), stderr: Data())
        }
    }
    task.cancel()
    let report = await task.value
    #expect(!report.isAvailable)
    #expect(report.snapshots.isEmpty)
    #expect(report.message?.contains("取消") == true)
}
