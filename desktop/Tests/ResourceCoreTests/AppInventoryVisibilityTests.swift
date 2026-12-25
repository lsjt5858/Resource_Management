import Foundation
@testable import ResourceCore
import Testing

@Suite struct AppInventoryVisibilityTests {
    private func writePlist(_ values: [String: String], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
        try data.write(to: url)
    }

    private func appRow(_ url: URL, name: String, bundleID: String? = nil) -> InstalledApp {
        InstalledApp(
            name: name, path: url.path,
            bundleID: bundleID.map(AppField.value) ?? .unknown,
            source: .value("App"), uninstallName: .value(name), size: .value("N/A")
        )
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("app-visibility-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test func aliasesAndNestedHelpersAreExcludedFromTrustedApps() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let applications = root.appendingPathComponent("Applications", isDirectory: true)
        let main = applications.appendingPathComponent("DoubaoWork.app", isDirectory: true)
        try writePlist(["CFBundleIdentifier": "com.work.pc.doubao", "CFBundleName": "DoubaoWork"],
                       to: main.appendingPathComponent("Contents/Info.plist"))
        let nestedHelper = main.appendingPathComponent("Contents/Helpers/DoubaoWork Browser.app", isDirectory: true)
        try writePlist(["CFBundleIdentifier": "com.work.pc.doubao.browser", "CFBundleName": "DoubaoWork Browser"],
                       to: nestedHelper.appendingPathComponent("Contents/Info.plist"))
        let alias = applications.appendingPathComponent("豆包工作浏览器.app")
        try Data("bookmark".utf8).write(to: alias)
        let missing = applications.appendingPathComponent("Missing.app")

        let rows = [
            appRow(main, name: "豆包工作", bundleID: "com.work.pc.doubao"),
            appRow(nestedHelper, name: "DoubaoWork Browser", bundleID: "com.work.pc.doubao.browser"),
            appRow(alias, name: "豆包工作浏览器"),
            appRow(missing, name: "Missing")
        ]
        let visible = AppInventoryVisibility.filterOnDisk(rows)
        #expect(visible.map(\.path) == [main.path])
        #expect(AppInventoryVisibility.isNestedAppPath(nestedHelper.path))
        #expect(!AppInventoryVisibility.isNestedAppPath(main.path))
    }

    @Test func exactHelperBundleIDIsExcludedWithoutPrefixWildcard() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let applications = root.appendingPathComponent("Applications", isDirectory: true)
        let main = applications.appendingPathComponent("DoubaoWork.app", isDirectory: true)
        try writePlist(["CFBundleIdentifier": "com.work.pc.doubao", "CFBundleName": "DoubaoWork"],
                       to: main.appendingPathComponent("Contents/Info.plist"))
        let embeddedHelper = main.appendingPathComponent("Contents/Helpers/DoubaoWork Browser.app", isDirectory: true)
        try writePlist(["CFBundleIdentifier": "com.work.pc.doubao.browser",
                        "CFBundleName": "DoubaoWork Browser"],
                       to: embeddedHelper.appendingPathComponent("Contents/Info.plist"))

        let siblingHelper = applications.appendingPathComponent("DoubaoWork Browser.app", isDirectory: true)
        try writePlist(["CFBundleIdentifier": "com.work.pc.doubao.browser",
                        "CFBundleName": "DoubaoWork Browser"],
                       to: siblingHelper.appendingPathComponent("Contents/Info.plist"))
        let similarlyNamed = applications.appendingPathComponent("DoubaoNotes.app", isDirectory: true)
        try writePlist(["CFBundleIdentifier": "com.work.pc.doubao.notes", "CFBundleName": "DoubaoNotes"],
                       to: similarlyNamed.appendingPathComponent("Contents/Info.plist"))
        let unrelated = applications.appendingPathComponent("Other.app", isDirectory: true)
        try writePlist(["CFBundleIdentifier": "org.example.other", "CFBundleName": "Other"],
                       to: unrelated.appendingPathComponent("Contents/Info.plist"))

        let rows = [
            appRow(main, name: "豆包工作", bundleID: "com.work.pc.doubao"),
            appRow(siblingHelper, name: "DoubaoWork Browser", bundleID: "com.work.pc.doubao.browser"),
            appRow(similarlyNamed, name: "DoubaoNotes", bundleID: "com.work.pc.doubao.notes"),
            appRow(unrelated, name: "Other", bundleID: "org.example.other")
        ]
        let visible = AppInventoryVisibility.filterExactHelpers(rows)
        #expect(visible.map(\.path) == [main.path, similarlyNamed.path, unrelated.path])
        let identity = AppBundleIdentity.read(appPath: main.path, fallbackName: "豆包工作",
                                             fallbackBundleID: "com.work.pc.doubao")
        #expect(identity.helperBundleIDs == ["com.work.pc.doubao.browser"])
        #expect(!identity.helperBundleIDs.contains("com.work.pc.doubao"))
    }

    @Test func liveInventoryVisibilityKeepsOnlyDirectoriesWhenRequested() async throws {
        guard let root = ProcessInfo.processInfo.environment["RESOURCE_LIVE_CHECKOUT"] else { return }
        let cli = ReadOnlyCLI(root: URL(fileURLWithPath: root))
        let raw = try await cli.applications().apps
        let visible = AppInventoryVisibility.filterExactHelpers(raw)
        let hadNonBundle = raw.contains {
            !AppInventoryVisibility.isBundleDirectory(path: $0.path) || AppInventoryVisibility.isNestedAppPath($0.path)
        }
        if hadNonBundle { #expect(visible.count < raw.count) }
        #expect(visible.count <= raw.count)
        #expect(visible.allSatisfy {
            AppInventoryVisibility.isBundleDirectory(path: $0.path) && !AppInventoryVisibility.isNestedAppPath($0.path)
        })
        #expect(AppInventoryVisibility.filterExactHelpers(visible).map(\.path) == visible.map(\.path))
    }
}
