import Darwin
import Foundation
import Testing
@testable import ResourceCore

// F140 / F145 / F150 / F151 · 系统优化只读检查续作。所有用例只在临时夹具目录中运行，
// 不访问真实 HOME、系统偏好或磁盘镜像，也不执行真实 hdiutil。

private func ofRoot(_ label: String) throws -> URL {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("optimize-followup-\(label)-\(UUID())", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    return root
}

@discardableResult
private func ofDirectory(_ root: URL, _ relative: String) throws -> URL {
    let url = root.appendingPathComponent(relative, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func ofWritePlist(_ object: Any, to url: URL) throws {
    let data = try PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)
    try data.write(to: url)
}

private func ofMalformedPlist() -> Data {
    Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict><key>broken</key><string>unterminated".utf8)
}

private func ofAllStrings(_ value: Any) -> [String] {
    if let string = value as? String { return [string] }
    let mirror = Mirror(reflecting: value)
    switch mirror.displayStyle {
    case .optional:
        guard let child = mirror.children.first else { return [] }
        return ofAllStrings(child.value)
    case .collection, .set, .struct, .class, .tuple, .enum:
        return mirror.children.flatMap { ofAllStrings($0.value) }
    default:
        return []
    }
}

private actor OFRunnerRecorder {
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

// MARK: - F140 旧版覆写

@Test func legacyOverridesAuditDetectsTruthyAppNapAndDiskImageKeys() throws {
    let fm = FileManager.default
    let root = try ofRoot("legacy-basic")
    defer { try? fm.removeItem(at: root) }
    let prefs = try ofDirectory(root, "Library/Preferences")
    let globalURL = prefs.appendingPathComponent(".GlobalPreferences.plist")
    let diskURL = prefs.appendingPathComponent("com.apple.frameworks.diskimages.plist")
    try ofWritePlist(["NSAppSleepDisabled": true], to: globalURL)
    try ofWritePlist([
        "skip-verify": 1,
        "skip-verify-locked": " YeS ",
        "skip-verify-remote": 0
    ], to: diskURL)
    let globalBytes = try Data(contentsOf: globalURL)
    let diskBytes = try Data(contentsOf: diskURL)

    let report = LegacyOverridesAudit.scan(root: root)
    #expect(report.findings.map(\.kind) == [
        .appNapDisabled,
        .diskImageSkipVerify,
        .diskImageSkipVerifyLocked
    ])
    #expect(report.findings.map(\.key) == [
        "NSAppSleepDisabled", "skip-verify", "skip-verify-locked"
    ])
    #expect(report.findings[0].preferencePath == "Library/Preferences/.GlobalPreferences.plist")
    #expect(report.findings[1].preferencePath == "Library/Preferences/com.apple.frameworks.diskimages.plist")
    #expect(report.findings[0].label.contains("App Nap"))
    #expect(report.findings[1].label.contains("skip-verify"))
    #expect(report.checkedFiles == [
        "Library/Preferences/.GlobalPreferences.plist",
        "Library/Preferences/com.apple.frameworks.diskimages.plist"
    ])
    #expect(report.incomplete.isEmpty)
    #expect(try Data(contentsOf: globalURL) == globalBytes)
    #expect(try Data(contentsOf: diskURL) == diskBytes)
    #expect(LegacyOverridesAudit.isTruthy(true))
    #expect(LegacyOverridesAudit.isTruthy(NSNumber(value: 1)))
    #expect(LegacyOverridesAudit.isTruthy("YES"))
    #expect(!LegacyOverridesAudit.isTruthy(NSNumber(value: 2)))
    #expect(!LegacyOverridesAudit.isTruthy(false))
    #expect(!LegacyOverridesAudit.isTruthy(" no "))

    let strings = ofAllStrings(report)
    #expect(strings.allSatisfy { !$0.contains(root.path) })
    #expect(LegacyOverridesAudit.note.contains("只读"))
}

@Test func legacyOverridesAuditTreatsFalseWhitespaceAndCorruptPlistsConservatively() throws {
    let fm = FileManager.default
    let root = try ofRoot("legacy-invalid")
    let outside = try ofRoot("legacy-outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }

    let missing = LegacyOverridesAudit.scan(root: root)
    #expect(missing == LegacyOverridesAudit.Report(findings: [], checkedFiles: [], incomplete: []))

    let prefs = try ofDirectory(root, "Library/Preferences")
    let globalURL = prefs.appendingPathComponent(".GlobalPreferences.plist")
    let diskURL = prefs.appendingPathComponent("com.apple.frameworks.diskimages.plist")
    let nonTruthyValues: [Any] = [false, NSNumber(value: 2), " no "]
    for value in nonTruthyValues {
        try ofWritePlist(["NSAppSleepDisabled": value], to: globalURL)
        let report = LegacyOverridesAudit.scan(root: root)
        #expect(report.findings.isEmpty)
        #expect(report.checkedFiles == ["Library/Preferences/.GlobalPreferences.plist"])
        #expect(report.incomplete.isEmpty)
    }

    try ofMalformedPlist().write(to: diskURL)
    let corrupt = LegacyOverridesAudit.scan(root: root)
    #expect(corrupt.findings.isEmpty)
    #expect(corrupt.checkedFiles == ["Library/Preferences/.GlobalPreferences.plist"])
    #expect(corrupt.incomplete == ["偏好文件无法解析：Library/Preferences/com.apple.frameworks.diskimages.plist"])

    try fm.removeItem(at: diskURL)
    let outsideDisk = outside.appendingPathComponent("outside.plist")
    try ofWritePlist(["skip-verify": true], to: outsideDisk)
    try fm.createSymbolicLink(at: diskURL, withDestinationURL: outsideDisk)
    let linked = LegacyOverridesAudit.scan(root: root)
    #expect(linked.findings.isEmpty)
    #expect(linked.incomplete == ["跳过符号链接或非目录：Library/Preferences/com.apple.frameworks.diskimages.plist"])

    try fm.removeItem(at: diskURL)
    var oversized = ofMalformedPlist()
    oversized.append(Data(repeating: 0x41, count: 512 * 1024 + 16))
    try oversized.write(to: diskURL)
    let tooLarge = LegacyOverridesAudit.scan(root: root)
    #expect(tooLarge.findings.isEmpty)
    #expect(tooLarge.incomplete == ["偏好文件超过读取上限：Library/Preferences/com.apple.frameworks.diskimages.plist"])
}

// MARK: - F145 已挂载磁盘镜像

@Test func mountedDiskImageAuditParsesImageMountPairsAndClassifiesCandidates() async throws {
    let fixture = """
    framework       : 671.140.2
    driver          : 671.140.2

    ================================================
    image-path      : /Library/Developer/CoreSimulator/Volumes/iOS_22A/SystemImage.dmg
    image-alias     : /Library/Developer/CoreSimulator/Volumes/iOS_22A/SystemImage.dmg
    /dev/disk9s1    Apple_HFS iOS_22A /Library/Developer/CoreSimulator/Volumes/iOS_22A

    ================================================
    image-path      : /System/Library/AssetsV2/system.dmg
    /dev/disk8s1    Apple_HFS SystemThing /Volumes/SystemThing

    ================================================
    image-path      : /Users/demo/Downloads/Sample.dmg
    image-alias     : /private/var/tmp/Sample.dmg
    /dev/disk4s1    Apple_HFS Sample /Volumes/Sample

    ================================================
    image-path      : /Users/demo/Other.bin
    /dev/disk5s1    Apple_HFS Other /Volumes/Other

    ================================================
    image-path      : /Users/demo/Unmounted.sparsebundle
    image-alias     : /Volumes/NotAMount

    ================================================
    image-path      : /Users/demo/Multi.iso
    /dev/disk6s1 Apple_HFS One /Volumes/One
    /dev/disk6s2 Apple_HFS Two /Volumes/Two
    """
    let recorder = OFRunnerRecorder()
    let report = await MountedDiskImageAudit.scan { executable, arguments, timeout, cap, environment in
        await recorder.append(.init(
            executable: executable.path,
            arguments: arguments,
            timeout: timeout,
            cap: cap,
            environment: environment
        ))
        return BoundedReadCommand.Result(status: 0, stdout: Data(fixture.utf8), stderr: Data())
    }
    #expect(report.available)
    #expect(report.reason == nil)
    #expect(report.images.map(\.imagePath) == [
        "/Library/Developer/CoreSimulator/Volumes/iOS_22A/SystemImage.dmg",
        "/System/Library/AssetsV2/system.dmg",
        "/Users/demo/Downloads/Sample.dmg",
        "/Users/demo/Other.bin",
        "/Users/demo/Multi.iso"
    ])
    let simulator = report.images[0]
    #expect(simulator.mountPaths == ["/Library/Developer/CoreSimulator/Volumes/iOS_22A"])
    #expect(simulator.isSystemManaged)
    #expect(simulator.isDetachCandidate == false)
    let system = report.images[1]
    #expect(system.isSystemManaged)
    #expect(system.isDetachCandidate == false)
    let userDMG = report.images[2]
    #expect(userDMG.mountPaths == ["/Volumes/Sample"])
    #expect(userDMG.isSystemManaged == false)
    #expect(userDMG.isDetachCandidate)
    let other = report.images[3]
    #expect(other.mountPaths == ["/Volumes/Other"])
    #expect(other.isDetachCandidate == false)
    let multi = report.images[4]
    #expect(multi.mountPaths == ["/Volumes/One", "/Volumes/Two"])
    #expect(multi.isDetachCandidate)
    #expect(!report.images.contains { $0.mountPaths.contains("/Volumes/NotAMount") })

    #expect(await recorder.count() == 1)
    let call = try #require(await recorder.first())
    #expect(call.executable == "/usr/bin/hdiutil")
    #expect(call.arguments == ["info"])
    #expect(call.timeout <= 4 && call.timeout > 0)
    #expect(call.cap == 1024 * 1024)
    #expect(call.environment.isEmpty)
    #expect(MountedDiskImageAudit.note.contains("只读"))
}

@Test func mountedDiskImageAuditMapsRunnerFailuresTimeoutsAndCancellation() async throws {
    func result(runner: @escaping MountedDiskImageAudit.CommandRunner) async -> MountedDiskImageAudit.Report {
        await MountedDiskImageAudit.scan(runner: runner)
    }

    let empty = await result { _, _, _, _, _ in
        BoundedReadCommand.Result(status: 0, stdout: Data("framework : 1\n".utf8), stderr: Data())
    }
    #expect(empty.available)
    #expect(empty.images.isEmpty)

    let timeout = await result { _, _, _, _, _ in throw CLIError.timeout }
    #expect(timeout.available == false)
    #expect(timeout.reason == "检查超时")
    let tooLarge = await result { _, _, _, _, _ in throw CLIError.tooLarge }
    #expect(tooLarge.reason == "返回结果超出上限")
    struct StubError: Error {}
    let failed = await result { _, _, _, _, _ in throw StubError() }
    #expect(failed.reason == "hdiutil 不可用或返回失败")
    let cancelled = await result { _, _, _, _, _ in throw CancellationError() }
    #expect(cancelled.reason == "检查已取消")
    let statusFailure = await result { _, _, _, _, _ in
        BoundedReadCommand.Result(status: 1, stdout: Data(), stderr: Data())
    }
    #expect(statusFailure.reason == "hdiutil 返回失败")
    let stderrFailure = await result { _, _, _, _, _ in
        BoundedReadCommand.Result(status: 0, stdout: Data("framework : 1\n".utf8), stderr: Data("warn".utf8))
    }
    #expect(stderrFailure.reason == "hdiutil 返回失败")
    let invalidUTF8 = await result { _, _, _, _, _ in
        BoundedReadCommand.Result(status: 0, stdout: Data([0xFF, 0xFE, 0x00]), stderr: Data())
    }
    #expect(invalidUTF8.reason == "返回结果无法识别")

    let recorder = OFRunnerRecorder()
    let zero = await MountedDiskImageAudit.scan(deadlineSeconds: 0) { executable, arguments, timeout, cap, environment in
        await recorder.append(.init(
            executable: executable.path,
            arguments: arguments,
            timeout: timeout,
            cap: cap,
            environment: environment
        ))
        return BoundedReadCommand.Result(status: 0, stdout: Data(), stderr: Data())
    }
    #expect(zero.reason == "检查时间预算已耗尽")
    #expect(await recorder.count() == 0)

    let preCancelled = await Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return await MountedDiskImageAudit.scan { executable, arguments, timeout, cap, environment in
            await recorder.append(.init(
                executable: executable.path,
                arguments: arguments,
                timeout: timeout,
                cap: cap,
                environment: environment
            ))
            return BoundedReadCommand.Result(status: 0, stdout: Data(), stderr: Data())
        }
    }.value
    #expect(preCancelled.reason == "检查已取消")
    #expect(await recorder.count() == 0)
}

// MARK: - F150 / F151 快速查看与图标缓存

@Test func quickLookCacheAuditMeasuresFixedTargetsWithoutFollowingLinks() throws {
    let fm = FileManager.default
    let root = try ofRoot("ql-basic")
    let outside = try ofRoot("ql-outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }
    let caches = try ofDirectory(root, "Library/Caches")
    let thumb = try ofDirectory(root, "Library/Caches/com.apple.QuickLook.thumbnailcache")
    try Data(repeating: 1, count: 100).write(to: thumb.appendingPathComponent("a.bin"))
    let sub = try ofDirectory(root, "Library/Caches/com.apple.QuickLook.thumbnailcache/sub")
    try Data(repeating: 2, count: 200).write(to: sub.appendingPathComponent("b.bin"))
    let deep = try ofDirectory(root, "Library/Caches/com.apple.QuickLook.thumbnailcache/sub/deep")
    try Data(repeating: 3, count: 300).write(to: deep.appendingPathComponent("c.bin"))
    let outsideBig = outside.appendingPathComponent("big.bin")
    try Data(repeating: 4, count: 5000).write(to: outsideBig)
    try fm.createSymbolicLink(at: thumb.appendingPathComponent("link.bin"), withDestinationURL: outsideBig)
    let iconFile = caches.appendingPathComponent("com.apple.iconservices")
    try Data(repeating: 5, count: 50).write(to: iconFile)

    let report = QuickLookCacheAudit.scan(root: root)
    #expect(report.targets.map(\.id) == [
        "Library/Caches/com.apple.QuickLook.thumbnailcache",
        "Library/Caches/com.apple.iconservices.store",
        "Library/Caches/com.apple.iconservices"
    ])
    #expect(report.targets.map(\.label) == [
        "快速查看缩略图缓存", "图标服务存储", "图标服务缓存"
    ])
    #expect(report.targets.map(\.role) == ["F150", "F151", "F151"])

    let thumbnail = report.targets[0]
    #expect(thumbnail.exists)
    #expect(thumbnail.logicalBytes == 600)
    #expect(thumbnail.isPartial)
    #expect(thumbnail.note?.contains("符号链接") == true)

    let store = report.targets[1]
    #expect(store.exists == false)
    #expect(store.logicalBytes == nil)
    #expect(store.isPartial == false)

    let icons = report.targets[2]
    #expect(icons.exists)
    #expect(icons.logicalBytes == 50)
    #expect(icons.isPartial == false)
    #expect(icons.note == nil)

    #expect(report.incomplete == ["快速查看缩略图缓存：跳过 1 个符号链接，大小为已测下界"])
    let strings = ofAllStrings(report)
    #expect(strings.allSatisfy { !$0.contains(root.path) })
    #expect(strings.allSatisfy { !$0.contains(outside.path) })
    #expect(QuickLookCacheAudit.note.contains("只读"))
}

@Test func quickLookCacheAuditHandlesLinksEmptyUnreadableZeroAndLimits() throws {
    let fm = FileManager.default
    let root = try ofRoot("ql-limits")
    let outside = try ofRoot("ql-limits-outside")
    defer {
        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outside)
    }
    try ofDirectory(root, "Library/Caches")
    // 空目录：实测零，不是未知。
    try ofDirectory(root, "Library/Caches/com.apple.QuickLook.thumbnailcache")
    // 目标本身是符号链接：不跟随。
    let outsideDir = try ofDirectory(outside, "outside")
    try Data(repeating: 9, count: 800).write(to: outsideDir.appendingPathComponent("big.bin"))
    try fm.createSymbolicLink(
        at: root.appendingPathComponent("Library/Caches/com.apple.iconservices.store"),
        withDestinationURL: outsideDir
    )
    // 不可读目录。
    let unreadable = try ofDirectory(root, "Library/Caches/com.apple.iconservices")
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: unreadable.path) }

    let report = QuickLookCacheAudit.scan(root: root)
    #expect(report.targets[0].exists)
    #expect(report.targets[0].logicalBytes == 0)
    #expect(report.targets[0].isPartial == false)
    #expect(report.targets[1].exists == false)
    #expect(report.targets[1].isPartial)
    #expect(report.targets[1].note?.contains("符号链接") == true)
    #expect(report.targets[1].logicalBytes == nil)
    #expect(report.targets[2].exists)
    #expect(report.targets[2].logicalBytes == nil)
    #expect(report.targets[2].isPartial)
    #expect(report.targets[2].note?.contains("无法读取") == true)
    #expect(report.incomplete.contains { $0.contains("图标服务存储") && $0.contains("符号链接") })
    #expect(report.incomplete.contains { $0.contains("图标服务缓存") && $0.contains("无法读取") })

    let limitRoot = try ofRoot("ql-entrylimit")
    defer { try? fm.removeItem(at: limitRoot) }
    let limitThumb = try ofDirectory(limitRoot, "Library/Caches/com.apple.QuickLook.thumbnailcache")
    try Data(repeating: 1, count: 10).write(to: limitThumb.appendingPathComponent("a.bin"))
    try Data(repeating: 2, count: 20).write(to: limitThumb.appendingPathComponent("b.bin"))
    let limited = QuickLookCacheAudit.scan(root: limitRoot, entryLimit: 1)
    #expect(limited.targets[0].exists)
    #expect(limited.targets[0].isPartial)
    #expect(limited.targets[0].note?.contains("条目上限") == true)
    #expect(limited.incomplete.contains { $0.contains("达到条目上限") })

    let depthRoot = try ofRoot("ql-depth")
    defer { try? fm.removeItem(at: depthRoot) }
    var nestedPath = "Library/Caches/com.apple.QuickLook.thumbnailcache"
    for index in 0..<34 {
        nestedPath += "/d\(index)"
    }
    let nested = try ofDirectory(depthRoot, nestedPath)
    try Data(repeating: 3, count: 7).write(to: nested.appendingPathComponent("deep.bin"))
    let depthReport = QuickLookCacheAudit.scan(root: depthRoot)
    #expect(depthReport.targets[0].exists)
    #expect(depthReport.targets[0].logicalBytes == 0)
    #expect(depthReport.targets[0].isPartial)
    #expect(depthReport.targets[0].note?.contains("超过目录深度上限") == true)

    let zero = QuickLookCacheAudit.scan(root: root, deadlineSeconds: 0)
    #expect(zero.targets.count == 3)
    #expect(zero.targets.allSatisfy { !$0.exists && $0.isPartial && $0.logicalBytes == nil })
    #expect(zero.targets.allSatisfy { $0.note?.contains("超过时间预算") == true })
    #expect(zero.incomplete.contains { $0.contains("超过时间预算") })
}
