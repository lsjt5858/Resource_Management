import Foundation
import Testing
@testable import ResourceCore

// F028 · 包内 helper 只读证据盘点。所有用例都在临时 fixture 中构造假 App，
// 自动化不读取宿主 App 目录，不派生进程，不执行包内可执行文件或脚本。

private func fixtureRoot() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("startup-bundle-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    return dir
}

private func writeXMLPlist(_ dict: [String: String], at url: URL) throws {
    var body = ""
    for (key, value) in dict {
        body += "<key>\(key)</key><string>\(value)</string>"
    }
    let xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict>\(body)</dict></plist>
    """
    try Data(xml.utf8).write(to: url)
}

private func makeApp(named name: String, in root: URL, bundleID: String) throws -> URL {
    let app = root.appendingPathComponent(name, isDirectory: true)
    let contents = app.appendingPathComponent("Contents", isDirectory: true)
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    try writeXMLPlist(["CFBundleIdentifier": bundleID],
                      at: contents.appendingPathComponent("Info.plist"))
    return app
}

@Test func validBundleCollectsDocumentedEmbeddedHelpers() async throws {
    let root = try fixtureRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let app = try makeApp(named: "PreviewEditor.app", in: root, bundleID: "dev.example.editor")
    let contents = app.appendingPathComponent("Contents")

    let agents = contents.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
    let daemons = contents.appendingPathComponent("Library/LaunchDaemons", isDirectory: true)
    let logins = contents.appendingPathComponent("Library/LoginItems", isDirectory: true)
    try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: daemons, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: logins, withIntermediateDirectories: true)

    try writeXMLPlist(["Label": "dev.example.editor.agent"],
                      at: agents.appendingPathComponent("editor.agent.plist"))
    try writeXMLPlist(["Label": "dev.example.editor.daemon"],
                      at: daemons.appendingPathComponent("editor.daemon.plist"))

    let helper = logins.appendingPathComponent("PreviewHelper.app", isDirectory: true)
    let helperContents = helper.appendingPathComponent("Contents", isDirectory: true)
    try FileManager.default.createDirectory(at: helperContents, withIntermediateDirectories: true)
    try writeXMLPlist(["CFBundleIdentifier": "dev.example.helper"],
                      at: helperContents.appendingPathComponent("Info.plist"))

    let report = try await StartupBundleInventory.scan(appURL: app)
    #expect(report.complete)
    #expect(report.appBundleID == "dev.example.editor")
    #expect(report.helpers.count == 3)

    let byKind = Dictionary(uniqueKeysWithValues: report.helpers.map { ($0.kind, $0) })
    #expect(byKind[.launchAgent]?.label == "dev.example.editor.agent")
    #expect(byKind[.launchDaemon]?.label == "dev.example.editor.daemon")
    #expect(byKind[.loginItem]?.label == "dev.example.helper")

    // 归属证据是包内包含关系：相对路径位于所选包 Contents 之下。
    #expect(report.helpers.allSatisfy { $0.relativePath.hasPrefix("Contents/Library/") })
    #expect(report.helpers.allSatisfy { $0.evidencePath.hasPrefix(app.path) })
    // 登记与运行均未核验，不推断状态。
    #expect(report.helpers.allSatisfy { $0.registration == .unverified && $0.running == .unverified })
}

@Test func emptyBundleReportsNoHelpersWithoutIssue() async throws {
    let root = try fixtureRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let app = try makeApp(named: "Bare.app", in: root, bundleID: "dev.example.bare")

    let report = try await StartupBundleInventory.scan(appURL: app)
    #expect(report.complete)
    #expect(report.appBundleID == "dev.example.bare")
    #expect(report.helpers.isEmpty)
    #expect(report.issues.isEmpty)
}

@Test func malformedPlistAndEndpointSymlinkAreReportedAndNotFollowed() async throws {
    let root = try fixtureRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let app = try makeApp(named: "Broken.app", in: root, bundleID: "dev.example.broken")
    let agents = app.appendingPathComponent("Contents/Library/LaunchAgents", isDirectory: true)
    let logins = app.appendingPathComponent("Contents/Library/LoginItems", isDirectory: true)
    try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: logins, withIntermediateDirectories: true)

    try Data("not a plist".utf8).write(to: agents.appendingPathComponent("broken.plist"))

    // 包内符号链接指向包外目标；扫描不跟随，包外目标保持原样。
    let outside = root.appendingPathComponent("Outside.app", isDirectory: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    let link = logins.appendingPathComponent("OutsideLink.app")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)

    let report = try await StartupBundleInventory.scan(appURL: app)
    #expect(!report.complete)
    #expect(report.helpers.contains { $0.state == .malformedPlist })
    #expect(!report.helpers.contains { $0.evidencePath.hasPrefix(outside.path) })
    #expect(FileManager.default.fileExists(atPath: outside.path))
}

@Test func intermediateLibrarySymlinkDoesNotEscapeBundle() async throws {
    let root = try fixtureRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let app = try makeApp(named: "Linked.app", in: root, bundleID: "dev.example.linked")

    // 包外目录里放一条 plist；包内 Library 符号链接到它。
    let outsideAgents = root.appendingPathComponent("OutsideAgents", isDirectory: true)
    try FileManager.default.createDirectory(at: outsideAgents, withIntermediateDirectories: true)
    try writeXMLPlist(["Label": "dev.example.outside.agent"],
                      at: outsideAgents.appendingPathComponent("outside.plist"))
    let libraryLink = app.appendingPathComponent("Contents/Library")
    try FileManager.default.createSymbolicLink(at: libraryLink, withDestinationURL: outsideAgents)

    let report = try await StartupBundleInventory.scan(appURL: app)
    #expect(!report.complete)
    #expect(report.helpers.isEmpty)
    #expect(!report.helpers.contains { $0.label == "dev.example.outside.agent" })
    #expect(report.issues.contains { $0.contains("符号链接") })
}

@Test func intermediateKindDirectorySymlinkDoesNotEscapeBundle() async throws {
    let root = try fixtureRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let app = try makeApp(named: "LinkedKind.app", in: root, bundleID: "dev.example.linkedkind")

    let outsideAgents = root.appendingPathComponent("OutsideAgents", isDirectory: true)
    try FileManager.default.createDirectory(at: outsideAgents, withIntermediateDirectories: true)
    try writeXMLPlist(["Label": "dev.example.outside.agent"],
                      at: outsideAgents.appendingPathComponent("outside.plist"))

    let library = app.appendingPathComponent("Contents/Library", isDirectory: true)
    try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
    let kindLink = library.appendingPathComponent("LaunchAgents")
    try FileManager.default.createSymbolicLink(at: kindLink, withDestinationURL: outsideAgents)

    let report = try await StartupBundleInventory.scan(appURL: app)
    #expect(!report.complete)
    #expect(report.helpers.isEmpty)
    #expect(!report.helpers.contains { $0.label == "dev.example.outside.agent" })
}

@Test func nestedHelperContentsSymlinkIsRejected() async throws {
    let root = try fixtureRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let app = try makeApp(named: "Nested.app", in: root, bundleID: "dev.example.nested")
    let logins = app.appendingPathComponent("Contents/Library/LoginItems", isDirectory: true)
    try FileManager.default.createDirectory(at: logins, withIntermediateDirectories: true)

    // 包外 helper 结构；包内 Helper.app/Contents 符号链接到它。
    let outsideHelperContents = root.appendingPathComponent("OutsideHelper/Contents", isDirectory: true)
    try FileManager.default.createDirectory(at: outsideHelperContents, withIntermediateDirectories: true)
    try writeXMLPlist(["CFBundleIdentifier": "dev.example.outside.helper"],
                      at: outsideHelperContents.appendingPathComponent("Info.plist"))
    let helperApp = logins.appendingPathComponent("Helper.app", isDirectory: true)
    try FileManager.default.createDirectory(at: helperApp, withIntermediateDirectories: true)
    let nestedLink = helperApp.appendingPathComponent("Contents")
    try FileManager.default.createSymbolicLink(at: nestedLink, withDestinationURL: outsideHelperContents)

    let report = try await StartupBundleInventory.scan(appURL: app)
    #expect(!report.complete)
    #expect(!report.helpers.contains { $0.label == "dev.example.outside.helper" })
}

@Test func nonAppAndMissingContentsAreReportedIncomplete() async throws {
    let root = try fixtureRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let looseDir = root.appendingPathComponent("NotAnApp", isDirectory: true)
    try FileManager.default.createDirectory(at: looseDir, withIntermediateDirectories: true)

    let loose = try await StartupBundleInventory.scan(appURL: looseDir)
    #expect(!loose.complete)
    #expect(loose.helpers.isEmpty)
    #expect(!loose.issues.isEmpty)

    let shell = root.appendingPathComponent("Shell.app", isDirectory: true)
    try FileManager.default.createDirectory(at: shell, withIntermediateDirectories: true)
    let shellReport = try await StartupBundleInventory.scan(appURL: shell)
    #expect(!shellReport.complete)
    #expect(shellReport.helpers.isEmpty)
}

@Test func referencedHelperIsNotExecuted() async throws {
    let root = try fixtureRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let app = try makeApp(named: "Scripted.app", in: root, bundleID: "dev.example.scripted")
    let resources = app.appendingPathComponent("Contents/Resources", isDirectory: true)
    try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)

    let marker = root.appendingPathComponent("executed-marker")
    let script = resources.appendingPathComponent("helper.sh")
    try Data("#!/bin/sh\ntouch '\(marker.path)'\n".utf8).write(to: script)

    let report = try await StartupBundleInventory.scan(appURL: app)
    #expect(report.complete)
    #expect(!FileManager.default.fileExists(atPath: marker.path))
}

@Test func attributionRequiresContainmentNotLabelPrefix() async throws {
    let root = try fixtureRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let app = try makeApp(named: "Editor.app", in: root, bundleID: "dev.example.editor")
    // 包外存在一条 Label 同名的 plist；归属只能来自包内包含关系。
    let outsideAgents = root.appendingPathComponent("OutsideAgents", isDirectory: true)
    try FileManager.default.createDirectory(at: outsideAgents, withIntermediateDirectories: true)
    try writeXMLPlist(["Label": "dev.example.editor.agent"],
                      at: outsideAgents.appendingPathComponent("editor.agent.plist"))

    let report = try await StartupBundleInventory.scan(appURL: app)
    #expect(report.complete)
    #expect(!report.helpers.contains { $0.label == "dev.example.editor.agent" })
}
