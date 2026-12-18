import Darwin
import Foundation
import Testing
@testable import ResourceCore

// F023 / F026 / F027 · 卸载只读审查续作。所有用例只在临时夹具目录中运行，
// 不访问真实 HOME、浏览器资料、配置文件或废纸篓，也不清除、删除或修改任何内容。

private func ufRoot(_ label: String) throws -> URL {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("uninstall-followup-\(label)-\(UUID())", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    return root
}

@discardableResult
private func ufDirectory(_ root: URL, _ relative: String) throws -> URL {
    let url = root.appendingPathComponent(relative, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func ufWritePlist(_ dictionary: [String: Any], to url: URL) throws {
    let data = try PropertyListSerialization.data(fromPropertyList: dictionary, format: .xml, options: 0)
    try data.write(to: url)
}

private func ufMakeBundle(at url: URL, bundleID: String?, version: String? = "1.0") throws {
    let contents = url.appendingPathComponent("Contents", isDirectory: true)
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    var info: [String: Any] = [:]
    if let bundleID { info["CFBundleIdentifier"] = bundleID }
    if let version { info["CFBundleShortVersionString"] = version }
    try ufWritePlist(info, to: contents.appendingPathComponent("Info.plist"))
}

private func ufAllStrings(_ value: Any) -> [String] {
    if let string = value as? String { return [string] }
    let mirror = Mirror(reflecting: value)
    switch mirror.displayStyle {
    case .optional:
        guard let child = mirror.children.first else { return [] }
        return ufAllStrings(child.value)
    case .collection, .set, .struct, .class, .tuple, .enum:
        return mirror.children.flatMap { ufAllStrings($0.value) }
    default:
        return []
    }
}

// MARK: - F023 浏览器个人资料审查

@Test func browserProfileAuditClassifiesKindsAndSensitiveEvidenceWithoutReadingContent() throws {
    let fm = FileManager.default
    let root = try ufRoot("browser-basic")
    let outside = try ufRoot("browser-outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }
    try ufDirectory(outside, "Profile 9")
    let outsideSecret = outside.appendingPathComponent("Profile 9/SECRET-OUTSIDE")
    try Data("SECRET-BROWSER-OUTSIDE".utf8).write(to: outsideSecret)

    let chrome = "Library/Application Support/Google/Chrome"
    let defaultDir = try ufDirectory(root, chrome + "/Default")
    try Data("SECRET-PASSWORD-DATABASE".utf8).write(to: defaultDir.appendingPathComponent("Login Data"))
    try fm.createDirectory(at: defaultDir.appendingPathComponent("Extensions"), withIntermediateDirectories: false)
    try Data("SECRET-COOKIE-DATABASE".utf8).write(to: (try ufDirectory(root, chrome + "/Default/Network"))
        .appendingPathComponent("Cookies"))
    try Data("SECRET-WEB-DATA".utf8).write(to: defaultDir.appendingPathComponent("Web Data"))

    let profile1 = try ufDirectory(root, chrome + "/Profile 1")
    try Data("plain".utf8).write(to: profile1.appendingPathComponent("History"))
    try ufDirectory(root, chrome + "/Guest Profile")
    try ufDirectory(root, chrome + "/System Profile")
    try ufDirectory(root, chrome + "/MiscProfile")
    try fm.createSymbolicLink(
        at: root.appendingPathComponent(chrome + "/Profile 9"),
        withDestinationURL: outside.appendingPathComponent("Profile 9")
    )

    // Edge 根为符号链接：拒绝跟随；Brave、Chromium 缺失。
    try ufDirectory(root, "Library/Application Support")
    try fm.createSymbolicLink(
        at: root.appendingPathComponent("Library/Application Support/Microsoft Edge"),
        withDestinationURL: outside
    )

    let report = BrowserProfileAudit.scan(root: root)
    #expect(report.browsers.map(\.id) == ["Google Chrome", "Microsoft Edge", "Brave", "Chromium"])
    #expect(report.browsers.map(\.root) == [
        "Library/Application Support/Google/Chrome",
        "Library/Application Support/Microsoft Edge",
        "Library/Application Support/BraveSoftware/Brave-Browser",
        "Library/Application Support/Chromium"
    ])
    #expect(report.browsers.map(\.scanned) == [true, false, false, false])

    let chromeProfiles = report.browsers[0].profiles
    #expect(chromeProfiles.map(\.name) == ["Default", "Guest Profile", "MiscProfile", "Profile 1", "System Profile"])
    #expect(chromeProfiles.map(\.kind) == [.personal, .shared, .unverified, .personal, .system])
    #expect(chromeProfiles.allSatisfy { $0.browser == "Google Chrome" })
    #expect(chromeProfiles.allSatisfy { !$0.path.hasPrefix("/") && !$0.id.hasPrefix("/") })

    let defaultProfile = try #require(chromeProfiles.first { $0.name == "Default" })
    #expect(defaultProfile.sensitivity == [
        "可能保存登录数据与密码",
        "可能包含扩展数据",
        "可能包含 Cookie 会话",
        "可能包含自动填充与支付线索（仅检查文件存在）"
    ])
    let plainProfile = try #require(chromeProfiles.first { $0.name == "Profile 1" })
    #expect(plainProfile.sensitivity.isEmpty)

    #expect(report.incomplete.contains { $0.contains("Profile 9") && $0.contains("符号链接") })
    #expect(report.incomplete.contains { $0.contains("Microsoft Edge") && $0.contains("符号链接") })
    let strings = ufAllStrings(report)
    #expect(strings.allSatisfy { !$0.contains("SECRET-") })
    #expect(strings.allSatisfy { !$0.contains(root.path) })
    #expect(BrowserProfileAudit.sensitiveNote.contains("钱包"))
    #expect(BrowserProfileAudit.limitations.contains { $0.contains("Safari") })
}

@Test func browserProfileAuditHonorsEntryLimitZeroBudgetAndSkipsNonProfileLinks() throws {
    let fm = FileManager.default
    let root = try ufRoot("browser-limits")
    let outside = try ufRoot("browser-limits-outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }
    let chrome = "Library/Application Support/Google/Chrome"
    try ufDirectory(root, chrome + "/Default")
    try ufDirectory(root, chrome + "/Profile 1")
    try fm.createSymbolicLink(
        at: root.appendingPathComponent(chrome + "/SingletonLock"),
        withDestinationURL: outside
    )
    // 非资料名称的符号链接（如 Chromium 锁文件）静默跳过，不产生不完整噪声。
    let normal = BrowserProfileAudit.scan(root: root)
    #expect(normal.browsers[0].profiles.count == 2)
    #expect(normal.incomplete.isEmpty)

    let limited = BrowserProfileAudit.scan(root: root, entryLimit: 1)
    #expect(limited.browsers[0].profiles.count <= 1)
    #expect(limited.incomplete.contains { $0.contains("条目达到上限（1）") })

    let zero = BrowserProfileAudit.scan(root: root, deadlineSeconds: 0)
    #expect(zero.browsers.isEmpty)
    #expect(zero.incomplete.contains { $0.contains("超过时间预算") })
}

// MARK: - F026 配置引用审查

@Test func configReferenceAuditFindsPathBundleIDAndNameWithTokenBoundaries() throws {
    let fm = FileManager.default
    let root = try ufRoot("config-basic")
    let outside = try ufRoot("config-outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }
    let appPath = root.appendingPathComponent("Apps/Example.app").path
    try ufDirectory(root, "Apps/Example.app")
    try ufDirectory(root, ".claude")

    let zsh = [
        "export EXAMPLE_APP=\"\(appPath)\"",
        "alias foo=\"com.example.foo\" # SECRET-CONFIG-VALUE",
        "echo Foo",
        "echo Foobar com.example.foo2",
        "echo myFoo",
        "echo \"\(appPath)/Contents\""
    ].joined(separator: "\n") + "\n"
    try Data(zsh.utf8).write(to: root.appendingPathComponent(".zshrc"))
    try Data("{\"reference\":\"com.example.foo\"}\n".utf8).write(
        to: root.appendingPathComponent(".claude/settings.json")
    )
    let outsideConfig = outside.appendingPathComponent("profile")
    try Data("echo \(appPath)\n".utf8).write(to: outsideConfig)
    try fm.createSymbolicLink(
        at: root.appendingPathComponent(".profile"),
        withDestinationURL: outsideConfig
    )

    let report = AppConfigReferenceAudit.scan(
        root: root,
        appName: "Foo",
        bundleID: "com.example.foo",
        appPath: appPath
    )

    #expect(report.appName == "Foo")
    #expect(report.bundleID == "com.example.foo")
    #expect(report.checkedFiles == [".zshrc", ".claude/settings.json"])
    #expect(report.references.map(\.configPath) == [
        ".zshrc", ".zshrc", ".zshrc", ".zshrc", ".claude/settings.json"
    ])
    #expect(report.references.map(\.lineNumber) == [1, 2, 3, 6, 1])
    #expect(report.references.map(\.kind) == [.appPath, .bundleID, .appName, .appPath, .bundleID])
    #expect(report.references.map(\.id).allSatisfy { !$0.hasPrefix("/") })
    #expect(report.incomplete.contains("跳过符号链接：.profile"))

    let strings = ufAllStrings(report)
    #expect(strings.allSatisfy { !$0.contains("SECRET-CONFIG-VALUE") })
    #expect(strings.allSatisfy { !$0.contains("export EXAMPLE_APP") })
    #expect(strings.allSatisfy { !$0.contains(root.path) })
    #expect(AppConfigReferenceAudit.note.contains("不展示或改写"))
}

@Test func configReferenceAuditSkipsLinksBinaryAndOversizedConfigs() throws {
    let fm = FileManager.default
    let root = try ufRoot("config-invalid")
    let outside = try ufRoot("config-invalid-outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }
    let appPath = root.appendingPathComponent("Apps/Example.app").path
    try ufDirectory(root, "Apps/Example.app")

    // .zshrc：符号链接，不跟随。
    let outsideZsh = outside.appendingPathComponent("zshrc")
    try Data("export X=\(appPath)\n".utf8).write(to: outsideZsh)
    try fm.createSymbolicLink(at: root.appendingPathComponent(".zshrc"), withDestinationURL: outsideZsh)

    // .bashrc：含 NUL 的非文本内容。
    var binary = Data("export X=\(appPath)\n".utf8)
    binary.append(0)
    try binary.write(to: root.appendingPathComponent(".bashrc"))

    // .profile：超过 256 KB 读取上限。
    var oversized = Data("export X=\(appPath)\n".utf8)
    oversized.append(Data(repeating: 0x41, count: 300 * 1024))
    try oversized.write(to: root.appendingPathComponent(".profile"))

    // .zprofile：正常匹配。
    try Data("export X=\(appPath)\n".utf8).write(to: root.appendingPathComponent(".zprofile"))

    // .config/fish 为符号链接目录，不跟随。
    try ufDirectory(root, ".config")
    let outsideFish = outside.appendingPathComponent("fish", isDirectory: true)
    try fm.createDirectory(at: outsideFish, withIntermediateDirectories: false)
    try Data("export X=\(appPath)\n".utf8).write(to: outsideFish.appendingPathComponent("config.fish"))
    try fm.createSymbolicLink(
        at: root.appendingPathComponent(".config/fish"),
        withDestinationURL: outsideFish
    )

    let report = AppConfigReferenceAudit.scan(
        root: root,
        appName: "Foo",
        bundleID: "com.example.foo",
        appPath: appPath
    )
    #expect(report.checkedFiles == [".zprofile"])
    #expect(report.references.map(\.configPath) == [".zprofile"])
    #expect(report.references.map(\.kind) == [.appPath])
    #expect(report.incomplete.contains("跳过符号链接：.zshrc"))
    #expect(report.incomplete.contains("跳过非文本配置：.bashrc"))
    #expect(report.incomplete.contains("配置超过读取上限：.profile"))
    #expect(report.incomplete.contains("跳过符号链接或非目录：.config/fish"))
}

@Test func configReferenceAuditCapsReferencesAndHandlesZeroBudgetAndInvalidApp() throws {
    let fm = FileManager.default
    let root = try ufRoot("config-caps")
    defer { try? fm.removeItem(at: root) }
    let lines = (0..<70).map { "alias foo\($0)=\"com.example.foo\"" }.joined(separator: "\n") + "\n"
    try Data(lines.utf8).write(to: root.appendingPathComponent(".zshrc"))

    let capped = AppConfigReferenceAudit.scan(
        root: root,
        appName: "Foo",
        bundleID: "com.example.foo",
        appPath: ""
    )
    #expect(capped.references.count == 64)
    #expect(capped.checkedFiles == [".zshrc"])
    #expect(capped.incomplete.contains { $0.contains("配置引用超过上限（64）") })
    #expect(capped.references.first?.lineNumber == 1)
    #expect(capped.references.last?.lineNumber == 64)

    let zero = AppConfigReferenceAudit.scan(
        root: root,
        appName: "Foo",
        bundleID: "com.example.foo",
        appPath: "",
        deadlineSeconds: 0
    )
    #expect(zero.references.isEmpty)
    #expect(zero.checkedFiles.isEmpty)
    #expect(zero.incomplete.contains { $0.contains("超过时间预算") })

    let invalid = AppConfigReferenceAudit.scan(
        root: root,
        appName: "unknown",
        bundleID: nil,
        appPath: ""
    )
    #expect(invalid.references.isEmpty)
    #expect(invalid.incomplete == ["应用信息无效，未检查配置引用"])
}

// MARK: - F027 废纸篓卸载联动

@Test func trashAuditListsOnlyRealAppDirectoriesWithMetadata() throws {
    let fm = FileManager.default
    let root = try ufRoot("trash-basic")
    let outside = try ufRoot("trash-outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }
    let outsideApp = outside.appendingPathComponent("Outside.app")
    try ufMakeBundle(at: outsideApp, bundleID: "com.example.outside", version: "9.9")

    let trash = try ufDirectory(root, ".Trash")
    try ufMakeBundle(at: trash.appendingPathComponent("Sample.app"), bundleID: "com.example.sample", version: "3.0")
    try ufDirectory(trash, "Broken.app/Contents")
    try Data("not an app".utf8).write(to: trash.appendingPathComponent("NotApp.txt"))
    try fm.createSymbolicLink(at: trash.appendingPathComponent("Link.app"), withDestinationURL: outsideApp)
    try ufMakeBundle(at: trash.appendingPathComponent("Sub/Inner.app"), bundleID: "com.example.inner")

    let report = TrashUninstallAudit.scan(root: root)
    #expect(report.trashScanned)
    #expect(report.apps.map(\.name) == ["Broken.app", "Sample.app"])
    #expect(report.apps.map(\.path) == [".Trash/Broken.app", ".Trash/Sample.app"])
    #expect(report.apps.allSatisfy { !$0.path.hasPrefix("/") && !$0.id.hasPrefix("/") })

    let broken = try #require(report.apps.first)
    #expect(broken.status == .unverifiable("无法读取应用包 Info.plist"))
    #expect(broken.bundleID == nil)
    #expect(broken.version == nil)

    let sample = try #require(report.apps.last)
    #expect(sample.status == .readable)
    #expect(sample.bundleID == "com.example.sample")
    #expect(sample.version == "3.0")

    #expect(report.incomplete == ["跳过符号链接：.Trash/Link.app"])
    let strings = ufAllStrings(report)
    #expect(strings.allSatisfy { !$0.contains("com.example.outside") })
    #expect(strings.allSatisfy { !$0.contains("com.example.inner") })
    #expect(strings.allSatisfy { !$0.contains(root.path) })
    #expect(TrashUninstallAudit.note.contains("只读"))
}

@Test func trashAuditHandlesMissingLinkedTrashAndLimits() throws {
    let fm = FileManager.default
    let missing = try ufRoot("trash-missing")
    defer { try? fm.removeItem(at: missing) }
    let missingReport = TrashUninstallAudit.scan(root: missing)
    #expect(missingReport == TrashUninstallAudit.Report(trashScanned: false, apps: [], incomplete: []))

    let linkedRoot = try ufRoot("trash-linked")
    let outside = try ufRoot("trash-linked-outside")
    defer {
        try? fm.removeItem(at: linkedRoot)
        try? fm.removeItem(at: outside)
    }
    try ufMakeBundle(at: outside.appendingPathComponent("Outside.app"), bundleID: "com.example.outside")
    try fm.createSymbolicLink(at: linkedRoot.appendingPathComponent(".Trash"), withDestinationURL: outside)
    let linkedReport = TrashUninstallAudit.scan(root: linkedRoot)
    #expect(linkedReport.trashScanned == false)
    #expect(linkedReport.apps.isEmpty)
    #expect(linkedReport.incomplete == ["用户废纸篓目录是符号链接或非目录，未检查"])

    let root = try ufRoot("trash-limits")
    defer { try? fm.removeItem(at: root) }
    let trash = try ufDirectory(root, ".Trash")
    for index in 0..<3 {
        try ufMakeBundle(at: trash.appendingPathComponent("App\(index).app"), bundleID: "com.example.app\(index)")
    }
    let limited = TrashUninstallAudit.scan(root: root, entryLimit: 1, maxApps: 8)
    #expect(limited.apps.count <= 1)
    #expect(limited.incomplete.contains { $0.contains("达到条目上限（1）") })

    let appLimited = TrashUninstallAudit.scan(root: root, entryLimit: 100, maxApps: 1)
    #expect(appLimited.apps.count == 1)
    #expect(appLimited.incomplete.contains { $0.contains("达到应用数量上限（1）") })

    let zero = TrashUninstallAudit.scan(root: root, deadlineSeconds: 0)
    #expect(zero.trashScanned)
    #expect(zero.apps.isEmpty)
    #expect(zero.incomplete.contains { $0.contains("超过时间预算") })
}
