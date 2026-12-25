import Foundation
@testable import ResourceCore
import Testing

@Suite struct NativeAppInventoryTests {
    private func writePlist(_ values: [String: Any], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
        try data.write(to: url)
    }

    private func writeStrings(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func makeHome() throws -> (home: URL, root: URL) {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("native-inventory-\(UUID().uuidString)", isDirectory: true)
        let root = home.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (home, root)
    }

    private func makeApp(_ root: URL, name: String, bundleID: String?, version: String? = "1.0",
                         displayName: String? = nil, developmentRegion: String = "English") throws -> URL {
        let app = root.appendingPathComponent("\(name).app", isDirectory: true)
        var info: [String: Any] = ["CFBundleName": name, "CFBundleDevelopmentRegion": developmentRegion]
        if let bundleID { info["CFBundleIdentifier"] = bundleID }
        if let version { info["CFBundleShortVersionString"] = version }
        if let displayName { info["CFBundleDisplayName"] = displayName }
        try writePlist(info, to: app.appendingPathComponent("Contents/Info.plist"))
        return app
    }

    @Test func scanDiscoversMainAppsAndLocalizedNamesWithoutNestedOrAliasEntries() throws {
        let fixture = try makeHome()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        let alpha = try makeApp(fixture.root, name: "Alpha", bundleID: "org.example.alpha",
                                version: "1.2.3", displayName: "Alpha Display")
        try writeStrings(#""CFBundleDisplayName" = "测试应用";"#,
                         to: alpha.appendingPathComponent("Contents/Resources/zh_CN.lproj/InfoPlist.strings"))
        let nestedHelper = fixture.root.appendingPathComponent("Alpha.app/Contents/Helpers/Helper.app/Contents/Info.plist")
        try writePlist(["CFBundleIdentifier": "org.example.alpha.helper"], to: nestedHelper)
        let gamma = try makeApp(fixture.root.appendingPathComponent("Group/Beta"),
                                name: "Gamma", bundleID: "org.example.gamma")
        let nested = try makeApp(fixture.root.appendingPathComponent("A/B"),
                                 name: "Nested", bundleID: "org.example.nested")
        let tooDeep = fixture.root.appendingPathComponent("A/B/C/TooDeep.app", isDirectory: true)
        try writePlist(["CFBundleIdentifier": "org.example.deep"], to: tooDeep.appendingPathComponent("Contents/Info.plist"))
        try Data("alias".utf8).write(to: fixture.root.appendingPathComponent("Alias.app"))
        let hidden = try makeApp(fixture.root, name: ".Hidden", bundleID: "org.example.hidden")

        let roots = [fixture.root]
        let scan = NativeAppInventory.scan(home: fixture.home, preferredLanguages: ["zh-Hans-CN", "en-US"], roots: roots)
        let byPath = Dictionary(uniqueKeysWithValues: scan.apps.map { ($0.path, $0) })
        #expect(Set(byPath.keys) == [
            alpha.standardizedFileURL.path, gamma.standardizedFileURL.path, nested.standardizedFileURL.path
        ])
        #expect(!byPath.keys.contains { $0.contains("Helper.app") || $0.contains("TooDeep.app")
            || $0.contains("Alias.app") || $0.contains(".Hidden.app") })
        let alphaRow = try #require(byPath[alpha.standardizedFileURL.path])
        #expect(alphaRow.name == "测试应用")
        #expect(alphaRow.bundle_id == .value("org.example.alpha"))
        #expect(alphaRow.source == .value("App"))
        #expect(alphaRow.uninstall_name == .value("测试应用"))
        #expect(alphaRow.size == .unknown)
        #expect(scan.metadata[alphaRow.path]?.version == "1.2.3")
        #expect(byPath[gamma.standardizedFileURL.path]?.name == "Gamma")
        #expect(byPath[nested.standardizedFileURL.path]?.name == "Nested")
        #expect(scan.evidence.searchPathMtimes[roots[0].path] != nil)
        #expect(scan.evidence.appFingerprints.count == 3)
    }

    @Test func cacheValidationDetectsLanguageMetadataVersionAndRootChanges() throws {
        let fixture = try makeHome()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        let roots = [fixture.root]
        let languages = ["zh-Hans-CN", "en-US"]
        let alpha = try makeApp(fixture.root, name: "Alpha", bundleID: "org.example.alpha", version: "1.0")
        let scan = NativeAppInventory.scan(home: fixture.home, preferredLanguages: languages, roots: roots)
        #expect(NativeAppInventory.isCacheValid(evidence: scan.evidence, apps: scan.apps,
                                                home: fixture.home, preferredLanguages: languages, roots: roots))
        #expect(!NativeAppInventory.isCacheValid(evidence: scan.evidence, apps: scan.apps,
                                                 home: fixture.home, preferredLanguages: ["en-US"], roots: roots))

        let cacheURL = fixture.home.appendingPathComponent("cache.json")
        let sized = scan.apps.map { $0.withSize("12MB") }
        #expect(SoftwareInventoryCache.save(apps: sized, metadata: scan.metadata, droppedRows: 0,
                                            partialRows: 0, evidence: scan.evidence, to: cacheURL))
        let loaded = try #require(SoftwareInventoryCache.load(from: cacheURL))
        #expect(loaded.evidence == scan.evidence)
        let preserved = NativeAppInventory.scan(previous: loaded, home: fixture.home,
                                                preferredLanguages: languages, roots: roots)
        #expect(preserved.apps.first?.size == .value("12MB"))

        let plist = alpha.appendingPathComponent("Contents/Info.plist")
        let originalDate = try #require(try FileManager.default.attributesOfItem(atPath: plist.path)[.modificationDate] as? Date)
        try writePlist(["CFBundleIdentifier": "org.example.alpha", "CFBundleName": "Alpha",
                        "CFBundleShortVersionString": "2.0"], to: plist)
        try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: plist.path)
        #expect(!NativeAppInventory.isCacheValid(evidence: scan.evidence, apps: scan.apps,
                                                 home: fixture.home, preferredLanguages: languages, roots: roots))
        let changed = NativeAppInventory.scan(previous: loaded, home: fixture.home,
                                              preferredLanguages: languages, roots: roots)
        #expect(changed.apps.first?.size == .unknown)

        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)],
                                              ofItemAtPath: fixture.root.path)
        #expect(!NativeAppInventory.isCacheValid(evidence: preserved.evidence, apps: preserved.apps,
                                                 home: fixture.home, preferredLanguages: languages, roots: roots))
        try FileManager.default.removeItem(at: alpha)
        #expect(!NativeAppInventory.isCacheValid(evidence: preserved.evidence, apps: preserved.apps,
                                                 home: fixture.home, preferredLanguages: languages, roots: roots))
    }

    @Test func lprojCandidatesFollowLocaleSpellingOrder() {
        #expect(NativeAppInventory.lprojCandidates("zh-Hans-CN")
            == ["zh-Hans-CN", "zh_Hans_CN", "zh-Hans", "zh_Hans", "zh_CN", "zh-CN", "zh"])
    }

    @Test func liveNativeScanMatchesCLIInventoryWhenRequested() throws {
        guard let cachePath = ProcessInfo.processInfo.environment["RESOURCE_LIVE_SOFTWARE_CACHE"] else { return }
        let cached = try #require(SoftwareInventoryCache.load(from: URL(fileURLWithPath: cachePath)))
        let started = Date()
        let scan = NativeAppInventory.scan(previous: cached)
        let elapsed = Date().timeIntervalSince(started)
        let expected = Dictionary(uniqueKeysWithValues: cached.apps().map { ($0.path, $0) })
        let actual = Dictionary(uniqueKeysWithValues: scan.apps.map { ($0.path, $0) })
        #expect(Set(actual.keys) == Set(expected.keys))
        for (path, old) in expected {
            guard let row = actual[path] else { continue }
            #expect(row.name == old.name)
            #expect(row.bundle_id == old.bundle_id)
        }
        let validationStarted = Date()
        let valid = NativeAppInventory.isCacheValid(evidence: scan.evidence, apps: scan.apps)
        let validationElapsed = Date().timeIntervalSince(validationStarted)
        #expect(valid)
        print(String(format: "native-scan %.3fs validate %.3fs apps=%d",
                     elapsed, validationElapsed, scan.apps.count))
    }
}
