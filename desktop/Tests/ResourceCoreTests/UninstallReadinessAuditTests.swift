import Darwin
import Foundation
import Testing
@testable import ResourceCore

// F021 / F022 / F024 / F025 · 卸载只读审查。所有用例只在临时夹具目录中运行，
// 不访问真实 HOME、应用目录或群组容器，也不执行 lsof、卸载、退出进程或删除。

private struct UninstallFixtureFailure: Error {}

private func urRoot(_ label: String) throws -> URL {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("uninstall-\(label)-\(UUID())", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    return root
}

private func urDirectory(_ root: URL, _ relative: String) throws -> URL {
    let url = root.appendingPathComponent(relative, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func urWritePlist(_ dictionary: [String: Any], to url: URL) throws {
    let data = try PropertyListSerialization.data(fromPropertyList: dictionary, format: .xml, options: 0)
    try data.write(to: url)
}

private func urMakeBundle(
    at url: URL,
    bundleID: String?,
    version: String? = "1.0",
    extraInfo: [String: Any] = [:],
    receiptContent: String? = nil
) throws {
    let contents = url.appendingPathComponent("Contents", isDirectory: true)
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    var info = extraInfo
    if let bundleID { info["CFBundleIdentifier"] = bundleID }
    if let version { info["CFBundleShortVersionString"] = version }
    try urWritePlist(info, to: contents.appendingPathComponent("Info.plist"))
    if let receiptContent {
        let receiptDir = contents.appendingPathComponent("_MASReceipt", isDirectory: true)
        try FileManager.default.createDirectory(at: receiptDir, withIntermediateDirectories: false)
        try Data(receiptContent.utf8).write(to: receiptDir.appendingPathComponent("receipt"))
    }
}

private func urAllStrings(_ value: Any) -> [String] {
    if let string = value as? String { return [string] }
    let mirror = Mirror(reflecting: value)
    switch mirror.displayStyle {
    case .optional:
        guard let child = mirror.children.first else { return [] }
        return urAllStrings(child.value)
    case .collection, .set, .struct, .class, .tuple, .enum:
        return mirror.children.flatMap { urAllStrings($0.value) }
    default:
        return []
    }
}

private func urApp(
    _ name: String,
    path: String,
    bundleID: String? = nil,
    source: String? = nil,
    uninstallName: String? = nil
) -> InstalledApp {
    InstalledApp(
        name: name,
        path: path,
        bundleID: bundleID.map { .value($0) } ?? .unknown,
        source: source.map { .value($0) } ?? .unknown,
        uninstallName: uninstallName.map { .value($0) } ?? .unknown
    )
}

// MARK: - F021 残留证据审查

@Test func remnantAuditMatchesExactBundleIDAndNameWithoutSimilarNames() throws {
    let fm = FileManager.default
    let root = try urRoot("remnant-basic")
    defer { try? fm.removeItem(at: root) }

    try urDirectory(root, "Library/Application Support/com.example.notes")
    try urDirectory(root, "Library/Caches/com.example.notes")
    try urDirectory(root, "Library/Caches/示例笔记")
    try urDirectory(root, "Library/Caches/com.example.notes-helper")
    try urDirectory(root, "Library/Caches/Notes")
    try urDirectory(root, "Library/Preferences")
    try Data("not a plist read".utf8).write(
        to: root.appendingPathComponent("Library/Preferences/com.example.notes.plist")
    )
    try Data("name only".utf8).write(
        to: root.appendingPathComponent("Library/Preferences/示例笔记.plist")
    )
    try urDirectory(root, "Library/Logs/com.example.notes")
    try urDirectory(root, "Library/Saved Application State/com.example.notes.savedState")
    try urDirectory(root, "Library/Containers/com.example.notes")
    try urDirectory(root, "Library/HTTPStorages/com.example.notes")
    try urDirectory(root, "Library/WebKit/com.example.notes")
    // 相似名称与相邻兄弟目录均不得匹配。
    try urDirectory(root, "Library/Application Support/示例笔记备份")
    try urDirectory(root, "Library/Containers/示例笔记")

    let report = AppRemnantAudit.scan(
        root: root,
        appName: "示例笔记",
        bundleID: "com.example.notes"
    )

    #expect(report.appName == "示例笔记")
    #expect(report.bundleID == "com.example.notes")
    #expect(report.checkedCategories == ["应用支持", "缓存", "偏好设置", "日志", "窗口状态", "沙盒容器", "HTTP 存储", "WebKit 数据"])
    #expect(report.incomplete.isEmpty)

    #expect(report.autoMatches.map(\.path) == [
        "Library/Application Support/com.example.notes",
        "Library/Caches/com.example.notes",
        "Library/Preferences/com.example.notes.plist",
        "Library/Logs/com.example.notes",
        "Library/Saved Application State/com.example.notes.savedState",
        "Library/Containers/com.example.notes",
        "Library/HTTPStorages/com.example.notes",
        "Library/WebKit/com.example.notes"
    ])
    #expect(report.autoMatches.allSatisfy { $0.clue == "Bundle ID 精确匹配" })
    #expect(report.autoMatches.first { $0.category == "偏好设置" }?.isDirectory == false)
    #expect(report.autoMatches.first { $0.category == "应用支持" }?.isDirectory == true)

    #expect(report.needsConfirmation.map(\.path) == [
        "Library/Caches/示例笔记",
        "Library/Preferences/示例笔记.plist"
    ])
    #expect(report.needsConfirmation.allSatisfy { $0.clue.contains("需确认") })

    let paths = Set(report.findings.map(\.path))
    #expect(!paths.contains("Library/Application Support/示例笔记备份"))
    #expect(!paths.contains("Library/Containers/示例笔记"))
    #expect(!paths.contains("Library/Caches/com.example.notes-helper"))
    #expect(!paths.contains("Library/Caches/Notes"))
}

@Test func remnantAuditSkipsLinksAndHonorsEntryLimitAndZeroBudget() throws {
    let fm = FileManager.default
    let root = try urRoot("remnant-links")
    let outside = try urRoot("remnant-outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }
    let secretFile = outside.appendingPathComponent("SECRET_OUTSIDE_CONTENT.txt")
    try Data("SECRET-REMNANT-CONTENT".utf8).write(to: secretFile)

    try urDirectory(root, "Library/Caches")
    // 符号链接条目只在名称会匹配时跳过并记录，不跟随目标。
    let link = root.appendingPathComponent("Library/Caches/com.example.notes")
    try fm.createSymbolicLink(at: link, withDestinationURL: outside)
    try urDirectory(root, "Library/Logs")
    try fm.createSymbolicLink(
        at: root.appendingPathComponent("Library/Logs/com.example.notes"),
        withDestinationURL: secretFile
    )

    let report = AppRemnantAudit.scan(root: root, appName: "示例笔记", bundleID: "com.example.notes")
    #expect(report.findings.isEmpty)
    #expect(report.incomplete.contains("跳过符号链接：Library/Caches/com.example.notes"))
    #expect(report.incomplete.contains("跳过符号链接：Library/Logs/com.example.notes"))
    #expect(urAllStrings(report).allSatisfy { !$0.contains("SECRET-REMNANT-CONTENT") })

    // 目录根为符号链接时拒绝扫描。
    let linkedRoot = try urRoot("remnant-linked-root")
    defer { try? fm.removeItem(at: linkedRoot) }
    try fm.createSymbolicLink(
        at: linkedRoot.appendingPathComponent("Library"),
        withDestinationURL: root.appendingPathComponent("Library")
    )
    let linkedReport = AppRemnantAudit.scan(root: linkedRoot, appName: "示例笔记", bundleID: "com.example.notes")
    #expect(linkedReport.findings.isEmpty)
    #expect(linkedReport.checkedCategories.isEmpty)
    #expect(linkedReport.incomplete.contains { $0.contains("Library") && $0.contains("符号链接") })

    // 条目上限：先读到无关条目后停止，不把未检查当作未发现。
    let limitedRoot = try urRoot("remnant-limit")
    defer { try? fm.removeItem(at: limitedRoot) }
    try urDirectory(limitedRoot, "Library/Application Support/aaa")
    try urDirectory(limitedRoot, "Library/Application Support/com.example.notes")
    let limited = AppRemnantAudit.scan(
        root: limitedRoot,
        appName: "示例笔记",
        bundleID: "com.example.notes",
        entryLimit: 1
    )
    #expect(limited.findings.isEmpty)
    #expect(limited.incomplete.contains { $0.contains("达到条目上限（1）") })

    // 零时间预算不返回任何候选，并说明不完整。
    let zero = AppRemnantAudit.scan(
        root: root,
        appName: "示例笔记",
        bundleID: "com.example.notes",
        deadlineSeconds: 0
    )
    #expect(zero.findings.isEmpty)
    #expect(zero.incomplete.contains { $0.contains("超过时间预算") })
}

@Test func remnantAuditHandlesMissingRootsInvalidNamesAndNameOnlyMatches() throws {
    let fm = FileManager.default
    let emptyRoot = try urRoot("remnant-empty")
    defer { try? fm.removeItem(at: emptyRoot) }
    let empty = AppRemnantAudit.scan(root: emptyRoot, appName: "示例笔记", bundleID: "com.example.notes")
    #expect(empty.findings.isEmpty)
    #expect(empty.checkedCategories.isEmpty)
    #expect(empty.incomplete.isEmpty)

    let invalid = AppRemnantAudit.scan(root: emptyRoot, appName: "unknown", bundleID: nil)
    #expect(invalid.findings.isEmpty)
    #expect(invalid.incomplete == ["应用名称或 Bundle ID 无效，未检查残留证据"])

    let traversal = AppRemnantAudit.scan(root: emptyRoot, appName: "../etc", bundleID: "bad/id")
    #expect(traversal.findings.isEmpty)
    #expect(traversal.incomplete == ["应用名称或 Bundle ID 无效，未检查残留证据"])

    let root = try urRoot("remnant-name-only")
    defer { try? fm.removeItem(at: root) }
    try urDirectory(root, "Library/Caches/示例笔记")
    try urDirectory(root, "Library/Caches/Other")
    let nameOnly = AppRemnantAudit.scan(root: root, appName: "示例笔记", bundleID: nil)
    #expect(nameOnly.bundleID == nil)
    #expect(nameOnly.autoMatches.isEmpty)
    #expect(nameOnly.needsConfirmation.map(\.path) == ["Library/Caches/示例笔记"])
    #expect(nameOnly.findings.allSatisfy { !$0.path.hasPrefix("/") && !$0.id.hasPrefix("/") })
    #expect(urAllStrings(nameOnly).allSatisfy { !$0.contains(root.path) })
}

// MARK: - F022 多副本与共享容器保护

@Test func copyProtectionFindsDuplicateBundleIDsIgnoringUnknownAndNameOnly() throws {
    let root = try urRoot("copy-duplicates")
    defer { try? FileManager.default.removeItem(at: root) }

    let apps = [
        urApp("示例笔记", path: "/Applications/示例笔记.app", bundleID: "com.example.notes"),
        urApp("示例笔记副本", path: "/Users/demo/Applications/示例笔记.app", bundleID: "com.example.notes"),
        urApp("示例笔记别名", path: "/Applications/./示例笔记.app/", bundleID: "com.example.notes"),
        urApp("唯一应用", path: "/Applications/唯一.app", bundleID: "com.example.unique"),
        urApp("示例笔记", path: "/Applications/无标识.app"),
        urApp("未知标识", path: "/Applications/未知.app", bundleID: "unknown")
    ]

    let report = AppCopyProtectionAudit.scan(root: root, apps: apps)
    #expect(report.checkedApps == apps.count)
    #expect(report.duplicates.count == 1)
    let group = try #require(report.duplicates.first)
    #expect(group.id == "com.example.notes")
    #expect(group.bundleID == "com.example.notes")
    #expect(group.copies.count == 2)
    #expect(group.copies.map(\.path) == [
        "/Applications/示例笔记.app",
        "/Users/demo/Applications/示例笔记.app"
    ])
    #expect(group.copies.map(\.name) == ["示例笔记", "示例笔记副本"])
    #expect(report.sharedContainers.scanned == false)
    #expect(report.sharedContainers.total == 0)
    #expect(report.sharedContainers.possibleMatches.isEmpty)
    #expect(report.incomplete.isEmpty)
    #expect(AppCopyProtectionAudit.retentionNote.contains("保留"))
}

@Test func copyProtectionGroupContainersMarkPossibleMatchesAndSkipLinks() throws {
    let fm = FileManager.default
    let root = try urRoot("copy-groups")
    let outside = try urRoot("copy-groups-outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }
    try urDirectory(outside, "group.com.example.notes.outside")
    let containers = try urDirectory(root, "Library/Group Containers")
    try urDirectory(containers, "group.com.example.notes")
    try urDirectory(containers, "group.com.example.notes.shared")
    try urDirectory(containers, "group.other.team")
    try fm.createSymbolicLink(
        at: containers.appendingPathComponent("group.link"),
        withDestinationURL: outside
    )
    try Data("not a directory".utf8).write(to: containers.appendingPathComponent("plain-file"))

    let apps = [
        urApp("示例笔记", path: "/Applications/示例笔记.app", bundleID: "com.example.notes"),
        urApp("其他应用", path: "/Applications/Other.app", bundleID: "com.example.other")
    ]
    let report = AppCopyProtectionAudit.scan(root: root, apps: apps)
    #expect(report.sharedContainers.scanned)
    #expect(report.sharedContainers.total == 3)
    #expect(report.sharedContainers.possibleMatches == [
        "group.com.example.notes",
        "group.com.example.notes.shared"
    ])
    #expect(!report.sharedContainers.possibleMatches.contains("group.link"))
    #expect(!report.sharedContainers.possibleMatches.contains("group.com.example.notes.outside"))
    #expect(report.incomplete.isEmpty)

    let limited = AppCopyProtectionAudit.scan(root: root, apps: apps, entryLimit: 2)
    #expect(limited.sharedContainers.scanned)
    #expect(limited.sharedContainers.total <= 2)
    #expect(limited.incomplete.contains { $0.contains("条目上限（2）") })
}

@Test func copyProtectionHandlesLinkedContainerRootAndZeroBudget() throws {
    let fm = FileManager.default
    let root = try urRoot("copy-linked-root")
    let outside = try urRoot("copy-linked-outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }
    try urDirectory(outside, "group.com.example.notes")
    try urDirectory(root, "Library")
    try fm.createSymbolicLink(
        at: root.appendingPathComponent("Library/Group Containers"),
        withDestinationURL: outside
    )
    let apps = [urApp("示例笔记", path: "/Applications/示例笔记.app", bundleID: "com.example.notes")]
    let linked = AppCopyProtectionAudit.scan(root: root, apps: apps)
    #expect(linked.sharedContainers.scanned == false)
    #expect(linked.sharedContainers.total == 0)
    #expect(linked.sharedContainers.possibleMatches.isEmpty)
    #expect(linked.incomplete.contains { $0.contains("Library/Group Containers") && $0.contains("符号链接") })

    let normalRoot = try urRoot("copy-zero")
    defer { try? fm.removeItem(at: normalRoot) }
    try urDirectory(normalRoot, "Library/Group Containers")
    try urDirectory(normalRoot, "Library/Group Containers/group.com.example.notes")
    let zero = AppCopyProtectionAudit.scan(
        root: normalRoot,
        apps: apps,
        deadlineSeconds: 0
    )
    #expect(zero.sharedContainers.scanned)
    #expect(zero.sharedContainers.total == 0)
    #expect(zero.incomplete.contains { $0.contains("超过时间预算") })
}

// MARK: - F024 来源感知审查

@Test func installSourceClassifiesReceiptHomebrewConflictUnverifiedAndUnreadable() throws {
    let fm = FileManager.default
    let root = try urRoot("source-classify")
    defer { try? fm.removeItem(at: root) }

    let store = root.appendingPathComponent("Store.app")
    try urMakeBundle(at: store, bundleID: "com.example.store", version: "1.2.3", receiptContent: "SECRET-RECEIPT-CONTENT")
    let brew = root.appendingPathComponent("Brew.app")
    try urMakeBundle(at: brew, bundleID: "com.example.brew", version: "2.0")
    let conflict = root.appendingPathComponent("Conflict.app")
    try urMakeBundle(at: conflict, bundleID: "com.example.conflict", version: "3.1", receiptContent: "SECRET-CONFLICT-RECEIPT")
    let plain = root.appendingPathComponent("Plain.app")
    try urMakeBundle(at: plain, bundleID: "com.example.plain", version: "4.0")
    let missing = root.appendingPathComponent("Missing.app")
    let target = root.appendingPathComponent("Target.app")
    try urMakeBundle(at: target, bundleID: "com.example.target", version: "5.0", receiptContent: "SECRET-TARGET-RECEIPT")
    let linked = root.appendingPathComponent("Linked.app")
    try fm.createSymbolicLink(at: linked, withDestinationURL: target)

    let apps = [
        urApp("商店应用", path: store.path, bundleID: "com.example.store", source: "App"),
        urApp("Homebrew 工具", path: brew.path, bundleID: "com.example.brew", source: "Homebrew", uninstallName: "example-brew"),
        urApp("冲突应用", path: conflict.path, bundleID: "com.example.conflict", source: "Homebrew", uninstallName: "example-conflict"),
        urApp("其他应用", path: plain.path, bundleID: "com.example.plain", source: "App"),
        urApp("未知来源", path: plain.path + "/", bundleID: "com.example.plain"),
        urApp("已消失", path: missing.path, bundleID: "com.example.missing", source: "App"),
        urApp("符号链接", path: linked.path, bundleID: "com.example.target", source: "App")
    ]
    // 同一标准化路径只保留首条（plain 与 未知来源 指向同一路径）。
    let report = AppInstallSourceAudit.scan(apps: apps)
    #expect(report.checked == 6)
    #expect(report.incomplete.isEmpty)
    let byID = Dictionary(uniqueKeysWithValues: report.entries.map { ($0.id, $0) })

    let storeEntry = try #require(byID[store.path])
    #expect(storeEntry.source == .appStore)
    #expect(storeEntry.source.label.contains("App Store"))
    #expect(storeEntry.bundleID == "com.example.store")
    #expect(storeEntry.version == "1.2.3")
    #expect(storeEntry.evidence.contains { $0.contains("存在 MAS 收据文件") })
    #expect(storeEntry.evidence.contains("CLI 清单来源为 App"))

    let brewEntry = try #require(byID[brew.path])
    #expect(brewEntry.source == .homebrewCask(token: "example-brew"))
    #expect(brewEntry.source.label.contains("example-brew"))
    #expect(brewEntry.evidence.contains("CLI 清单来源为 Homebrew"))
    #expect(brewEntry.evidence.contains("cask token：example-brew"))
    #expect(brewEntry.evidence.contains("包内未发现 MAS 收据"))

    let conflictEntry = try #require(byID[conflict.path])
    #expect(conflictEntry.source == .conflict)
    #expect(conflictEntry.bundleID == "com.example.conflict")

    let plainEntry = try #require(byID[plain.path])
    #expect(plainEntry.source == .unverified)
    #expect(plainEntry.evidence.contains("CLI 清单来源为 App"))
    #expect(!report.entries.contains { $0.name == "未知来源" })

    let missingEntry = try #require(byID[missing.path])
    #expect(missingEntry.source == .unreadable)
    #expect(missingEntry.evidence.first == "应用包路径不存在")

    let linkedEntry = try #require(byID[linked.path])
    #expect(linkedEntry.source == .unreadable)
    #expect(linkedEntry.evidence.first?.contains("符号链接") == true)

    let strings = urAllStrings(report)
    #expect(strings.allSatisfy { !$0.contains("SECRET-RECEIPT-CONTENT") })
    #expect(strings.allSatisfy { !$0.contains("SECRET-CONFLICT-RECEIPT") })
    #expect(strings.allSatisfy { !$0.contains("SECRET-TARGET-RECEIPT") })
}

@Test func installSourceDoesNotFollowLinkedPlistOrReceiptDirectoryAndBoundsPlist() throws {
    let fm = FileManager.default
    let root = try urRoot("source-links")
    let outside = try urRoot("source-outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }
    let outsidePlist = outside.appendingPathComponent("Info.plist")
    try urWritePlist(["CFBundleIdentifier": "com.example.linked", "CFBundleShortVersionString": "9.9"], to: outsidePlist)
    let outsideReceiptDir = outside.appendingPathComponent("Receipts", isDirectory: true)
    try fm.createDirectory(at: outsideReceiptDir, withIntermediateDirectories: false)
    try Data("SECRET-OUTSIDE-RECEIPT".utf8).write(to: outsideReceiptDir.appendingPathComponent("receipt"))

    // Info.plist 为符号链接：不跟随，判无法核验。
    let linkedPlistBundle = root.appendingPathComponent("LinkedPlist.app")
    try urDirectory(linkedPlistBundle, "Contents")
    try fm.createSymbolicLink(
        at: linkedPlistBundle.appendingPathComponent("Contents/Info.plist"),
        withDestinationURL: outsidePlist
    )
    // _MASReceipt 为符号链接：收据不可核验，不能判 App Store。
    let linkedReceiptBundle = root.appendingPathComponent("LinkedReceipt.app")
    try urMakeBundle(at: linkedReceiptBundle, bundleID: "com.example.receipt", version: "1.0")
    try fm.createSymbolicLink(
        at: linkedReceiptBundle.appendingPathComponent("Contents/_MASReceipt"),
        withDestinationURL: outsideReceiptDir
    )
    // 超大 Info.plist：不整体读取。
    let oversizedBundle = root.appendingPathComponent("Oversized.app")
    try urDirectory(oversizedBundle, "Contents")
    var oversize = Data("<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>com.example.big</string><key>padding</key><string>".utf8)
    oversize.append(Data(repeating: 0x41, count: 300 * 1024))
    oversize.append(Data("</string></dict></plist>".utf8))
    try oversize.write(to: oversizedBundle.appendingPathComponent("Contents/Info.plist"))
    // 无 Info.plist。
    let noPlistBundle = root.appendingPathComponent("NoPlist.app")
    try urDirectory(noPlistBundle, "Contents")

    let apps = [
        urApp("链接配置", path: linkedPlistBundle.path, source: "App"),
        urApp("链接收据", path: linkedReceiptBundle.path, source: "App"),
        urApp("超大配置", path: oversizedBundle.path, source: "App"),
        urApp("缺少配置", path: noPlistBundle.path, source: "App")
    ]
    let report = AppInstallSourceAudit.scan(apps: apps)
    let byID = Dictionary(uniqueKeysWithValues: report.entries.map { ($0.id, $0) })

    let linkedPlist = try #require(byID[linkedPlistBundle.standardizedFileURL.path])
    #expect(linkedPlist.source == .unreadable)
    #expect(linkedPlist.evidence.first?.contains("符号链接") == true)

    let linkedReceipt = try #require(byID[linkedReceiptBundle.standardizedFileURL.path])
    #expect(linkedReceipt.source == .unverified)
    #expect(linkedReceipt.bundleID == "com.example.receipt")
    #expect(linkedReceipt.evidence.contains { $0.contains("收据路径不可核验") })
    #expect(!linkedReceipt.evidence.contains { $0.contains("存在 MAS 收据文件") })

    let oversized = try #require(byID[oversizedBundle.standardizedFileURL.path])
    #expect(oversized.source == .unreadable)
    #expect(oversized.evidence.first?.contains("超出读取上限") == true)

    let noPlist = try #require(byID[noPlistBundle.standardizedFileURL.path])
    #expect(noPlist.source == .unreadable)
    #expect(noPlist.evidence.first?.contains("Info.plist") == true)

    let strings = urAllStrings(report)
    #expect(strings.allSatisfy { !$0.contains("SECRET-OUTSIDE-RECEIPT") })
    #expect(strings.allSatisfy { !$0.contains("com.example.linked") })
}

@Test func installSourceHonorsEntryLimitZeroBudgetAndStableEvidence() throws {
    let fm = FileManager.default
    let root = try urRoot("source-limits")
    defer { try? fm.removeItem(at: root) }
    for index in 0..<3 {
        try urMakeBundle(
            at: root.appendingPathComponent("App\(index).app"),
            bundleID: "com.example.app\(index)",
            version: "1.\(index)"
        )
    }
    let apps = (0..<3).map { index in
        urApp("应用 \(index)", path: root.appendingPathComponent("App\(index).app").path, source: "Homebrew", uninstallName: nil)
    }

    let limited = AppInstallSourceAudit.scan(apps: apps, entryLimit: 1)
    #expect(limited.entries.count == 1)
    #expect(limited.incomplete.contains { $0.contains("剩余 2 项未检查") })

    let zero = AppInstallSourceAudit.scan(apps: apps, deadlineSeconds: 0)
    #expect(zero.entries.isEmpty)
    #expect(zero.incomplete.contains { $0.contains("未检查") })

    let full = AppInstallSourceAudit.scan(apps: apps)
    #expect(full.entries.map(\.name) == ["应用 0", "应用 1", "应用 2"])
    #expect(full.entries.allSatisfy { $0.source == .homebrewCask(token: nil) })
    #expect(full.entries.allSatisfy { $0.source.label == "Homebrew cask" })
    #expect(AppInstallSourceAudit.limitations.count == 2)
}

// MARK: - F025 运行中或已变更审查

@Test func changeAuditComparesVersionIdentityMissingAndUnreadable() throws {
    let fm = FileManager.default
    let root = try urRoot("change-compare")
    defer { try? fm.removeItem(at: root) }
    let bundle = root.appendingPathComponent("Sample.app")
    try urMakeBundle(at: bundle, bundleID: "com.example.sample", version: "1.0")

    let initial = try readSnapshotOrFail(bundle.path)
    #expect(initial.bundleID == "com.example.sample")
    #expect(initial.version == "1.0")
    #expect(initial.path == bundle.standardizedFileURL.path)
    #expect(AppChangeRunningAudit.compare(baseline: initial, current: .success(initial)) == .unchanged)

    // 版本变化：同一目录身份下仍判已变更。
    try urWritePlist(
        ["CFBundleIdentifier": "com.example.sample", "CFBundleShortVersionString": "2.0"],
        to: bundle.appendingPathComponent("Contents/Info.plist")
    )
    let newVersion = try readSnapshotOrFail(bundle.path)
    #expect(AppChangeRunningAudit.compare(baseline: initial, current: .success(newVersion)) == .changed("版本已变化：1.0 → 2.0"))

    // Bundle ID 变化。
    try urWritePlist(
        ["CFBundleIdentifier": "com.example.renamed", "CFBundleShortVersionString": "1.0"],
        to: bundle.appendingPathComponent("Contents/Info.plist")
    )
    let newID = try readSnapshotOrFail(bundle.path)
    #expect(AppChangeRunningAudit.compare(baseline: initial, current: .success(newID)) == .changed("Bundle ID 已变化"))

    // 目录被替换：dev/ino 变化。
    try urWritePlist(
        ["CFBundleIdentifier": "com.example.sample", "CFBundleShortVersionString": "1.0"],
        to: bundle.appendingPathComponent("Contents/Info.plist")
    )
    let moved = root.appendingPathComponent("Moved.app")
    try fm.moveItem(at: bundle, to: moved)
    let replacement = root.appendingPathComponent("Sample.app")
    try urMakeBundle(at: replacement, bundleID: "com.example.sample", version: "1.0")
    let replaced = try readSnapshotOrFail(replacement.path)
    #expect(replaced.inode != initial.inode || replaced.device != initial.device)
    #expect(AppChangeRunningAudit.compare(baseline: initial, current: .success(replaced)) == .changed("应用包目录已被替换"))

    // 缺失与符号链接。
    try fm.removeItem(at: replacement)
    #expect(AppChangeRunningAudit.compare(baseline: initial, current: AppChangeRunningAudit.readSnapshot(at: replacement.path)) == .missing)
    let linked = root.appendingPathComponent("Linked.app")
    try fm.createSymbolicLink(at: linked, withDestinationURL: moved)
    #expect(AppChangeRunningAudit.readSnapshot(at: linked.path) == .failure(.notRealDirectory))

    // 缺少版本信息：不可核验。
    let noVersion = root.appendingPathComponent("NoVersion.app")
    try urMakeBundle(at: noVersion, bundleID: "com.example.noversion", version: nil)
    #expect(AppChangeRunningAudit.readSnapshot(at: noVersion.path) == .failure(.unreadable("缺少 Bundle ID 或版本信息")))

    // Info.plist 缺失：不可核验，不把缺少当作未变更。
    let noPlist = root.appendingPathComponent("NoPlist.app")
    try urDirectory(noPlist, "Contents")
    #expect(AppChangeRunningAudit.readSnapshot(at: noPlist.path) == .failure(.unreadable("无法读取应用包 Info.plist")))
}

@Test func changeAuditEstablishesBaselineMapsProbeStatesAndSkipsMissingBundle() async throws {
    let fm = FileManager.default
    let root = try urRoot("change-probe")
    defer { try? fm.removeItem(at: root) }
    let bundle = root.appendingPathComponent("Sample.app")
    try urMakeBundle(at: bundle, bundleID: "com.example.sample", version: "1.0")
    let snapshot = try readSnapshotOrFail(bundle.path)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let recorder = ProbeRecorder()

    // 首次没有基准：记录当前快照，不把「已记录基准」当作此前未变更。
    let first = await AppChangeRunningAudit.evaluate(
        appName: "示例应用",
        path: bundle.path,
        baseline: nil,
        now: now
    ) { url, deadline in
        await recorder.record(url: url, deadline: deadline)
        return .found
    }
    #expect(first.baselineRecordedNow)
    #expect(first.baseline == snapshot)
    #expect(first.current == snapshot)
    #expect(first.change == .baselineRecorded)
    #expect(first.running == .inUse("本次在当前用户可见进程中检测到打开项"))
    #expect(first.recheckAdvice.contains("重新"))
    #expect(first.checkedAt == now)

    let calls = await recorder.calls
    #expect(calls.count == 1)
    #expect(calls[0].url.standardizedFileURL.path == bundle.standardizedFileURL.path)
    #expect(calls[0].deadline > ProcessInfo.processInfo.systemUptime - 5)

    // 再次核对：与基准比较并映射不同探测结果。
    let expectations: [(CandidateEvidence.OpenHandles, AppChangeRunningAudit.RunningState)] = [
        (.notObserved, .notObserved),
        (.unknown(.timeout), .unknown("检查超时")),
        (.unknown(.unavailable), .unknown("工具、权限或返回结果不可用")),
        (.unknown(.outputLimit), .unknown("工具、权限或返回结果不可用"))
    ]
    for (outcome, expected) in expectations {
        let report = await AppChangeRunningAudit.evaluate(
            appName: "示例应用",
            path: bundle.path,
            baseline: snapshot,
            now: now
        ) { _, _ in outcome }
        #expect(report.baselineRecordedNow == false)
        #expect(report.change == .unchanged)
        #expect(report.running == expected)
    }

    // 缺失应用包：不调用探测，明确说明未检查运行状态。
    let missing = root.appendingPathComponent("Missing.app")
    let missingReport = await AppChangeRunningAudit.evaluate(
        appName: "已移除应用",
        path: missing.path,
        baseline: nil,
        now: now
    ) { url, _ in
        await recorder.record(url: url, deadline: 0)
        return .found
    }
    #expect(missingReport.change == .missing)
    #expect(missingReport.baseline == nil)
    #expect(missingReport.running == .unknown("应用包路径不可用，未检查运行状态"))
    #expect(await recorder.calls.count == 1)
}

@Test func changeAuditHandlesCancellationZeroBudgetAndDoesNotLeakMetadata() async throws {
    let fm = FileManager.default
    let root = try urRoot("change-cancel")
    defer { try? fm.removeItem(at: root) }
    let bundle = root.appendingPathComponent("Sample.app")
    try urMakeBundle(
        at: bundle,
        bundleID: "com.example.sample",
        version: "1.0",
        extraInfo: ["NSSecret": "SECRET-PLIST-VALUE"]
    )
    let snapshot = try readSnapshotOrFail(bundle.path)
    let recorder = ProbeRecorder()
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    // 已取消的任务：不读取、不探测，明确标为取消。
    let cancelled = await Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return await AppChangeRunningAudit.evaluate(
            appName: "示例应用",
            path: bundle.path,
            baseline: snapshot,
            now: now
        ) { url, deadline in
            await recorder.record(url: url, deadline: deadline)
            return .found
        }
    }.value
    #expect(cancelled.change == .unverifiable("检查已取消"))
    #expect(cancelled.running == .unknown("检查已取消"))
    #expect(await recorder.calls.isEmpty)

    // 零时间预算：读取快照后不调用探测。
    let zero = await AppChangeRunningAudit.evaluate(
        appName: "示例应用",
        path: bundle.path,
        baseline: snapshot,
        deadlineSeconds: 0,
        now: now
    ) { url, deadline in
        await recorder.record(url: url, deadline: deadline)
        return .found
    }
    #expect(zero.change == .unchanged)
    #expect(zero.running == .unknown("检查时间预算已耗尽"))
    #expect(await recorder.calls.isEmpty)

    // 链接应用包：不跟随，不探测。
    let linked = root.appendingPathComponent("Linked.app")
    try fm.createSymbolicLink(at: linked, withDestinationURL: bundle)
    let linkedReport = await AppChangeRunningAudit.evaluate(
        appName: "链接应用",
        path: linked.path,
        baseline: nil,
        now: now
    ) { url, deadline in
        await recorder.record(url: url, deadline: deadline)
        return .found
    }
    #expect(linkedReport.change == .unverifiable("应用包路径不是真实目录"))
    #expect(linkedReport.running == .unknown("应用包路径不可用，未检查运行状态"))
    #expect(await recorder.calls.isEmpty)

    // 报告只保留 Bundle ID / 版本，不泄漏 Info.plist 的其他键值内容。
    let normal = await AppChangeRunningAudit.evaluate(
        appName: "示例应用",
        path: bundle.path,
        baseline: snapshot,
        now: now
    ) { _, _ in .notObserved }
    #expect(normal.running == .notObserved)
    #expect(urAllStrings(normal).allSatisfy { !$0.contains("SECRET-PLIST-VALUE") })
}

private func readSnapshotOrFail(_ path: String) throws -> AppChangeRunningAudit.BundleSnapshot {
    switch AppChangeRunningAudit.readSnapshot(at: path) {
    case .success(let snapshot): return snapshot
    case .failure(let failure): throw UninstallFixtureFailure() // 期望成功
    }
}

private actor ProbeRecorder {
    struct Call: Sendable {
        let url: URL
        let deadline: TimeInterval
    }

    private var recorded: [Call] = []

    func record(url: URL, deadline: TimeInterval) {
        recorded.append(Call(url: url, deadline: deadline))
    }

    var calls: [Call] { recorded }
}
