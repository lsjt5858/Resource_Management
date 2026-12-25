import Foundation
import ResourceCore
import Testing

@Test func softwareInventoryCacheRoundTripsAppsAndMetadata() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("software-cache-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    let apps = [
        InstalledApp(name: "Alpha", path: "/Applications/Alpha.app",
                     bundleID: .value("example.alpha"), source: .value("App"),
                     uninstallName: .value("Alpha"), size: .value("12 MB")),
        InstalledApp(name: "Beta", path: "/Applications/Beta.app")
    ]
    let installed = Date(timeIntervalSince1970: 1_700_000_000)
    let lastUsed = Date(timeIntervalSince1970: 1_760_000_000)
    let metadata = [
        "/Applications/Alpha.app": AppLocalMetadata(version: "2.1", installedAt: installed, lastUsedAt: lastUsed)
    ]
    let evidence = CachedSoftwareInventory.Evidence(
        searchPathMtimes: ["/Applications": 1_700_000_000],
        appFingerprints: ["/Applications/Alpha.app": .init(bundleMtime: 1_700_000_001,
                                                           metadataMtime: 1_700_000_002, version: "2.1")],
        sourceVersion: NativeAppInventory.sourceVersion,
        preferredLanguages: ["zh-Hans-CN"]
    )
    #expect(SoftwareInventoryCache.save(apps: apps, metadata: metadata, droppedRows: 1, partialRows: 2,
                                        evidence: evidence, to: url))
    let loaded = try #require(SoftwareInventoryCache.load(from: url))
    #expect(loaded.droppedRows == 1 && loaded.partialRows == 2)
    #expect(loaded.evidence == evidence)
    #expect(loaded.apps().map(\.name) == ["Alpha", "Beta"])
    #expect(loaded.apps()[0].bundle_id == .value("example.alpha"))
    #expect(loaded.apps()[1].bundle_id == .unknown)
    let meta = loaded.metadata()["/Applications/Alpha.app"]
    #expect(meta?.version == "2.1")
    #expect(meta?.installedAt == installed)
    #expect(loaded.metadata()["/Applications/Beta.app"] == .unavailable)
    #expect(!SoftwareInventoryCache.save(apps: [], metadata: [:], droppedRows: 0, partialRows: 0, to: url))
    #expect(SoftwareInventoryCache.load(from: url)?.rows.count == 2)
}

@Test func softwareInventoryCacheRejectsMissingOrCorruptFile() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("software-cache-bad-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(SoftwareInventoryCache.load(from: url) == nil)
    try Data("not json".utf8).write(to: url)
    #expect(SoftwareInventoryCache.load(from: url) == nil)
}
