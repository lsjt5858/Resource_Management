import Foundation
import ResourceCore
import Testing
@testable import ResourceManagement

@Test func firstBatchSoftwareMatchesExactPositiveIdentity() throws {
    let data = Data("""
    [{"name":"Example","path":"/Applications/Example.app","bundle_id":"local.example"},
     {"name":"Example Copy","path":"/Applications/Example Copy.app","bundle_id":"local.example"},
     {"name":"Unknown","path":"/Applications/Unknown.app"}]
    """.utf8)
    let rows = try JSONDecoder().decode(AppInventory.self, from: data).apps
    #expect(rows.count == 3)
    let id = AppListEvidence.Identity(path: "/Applications/Example.app", bundleID: "local.example")
    #expect(rows.filter { AppListEvidence.matches($0, filter: .running, running: [id], updates: []) }.map(\.name) == ["Example"])
    #expect(rows.filter { AppListEvidence.matches($0, filter: .knownUpdate, running: [], updates: [id]) }.map(\.name) == ["Example"])
    #expect(rows.allSatisfy { AppListEvidence.matches($0, filter: .all, running: [], updates: []) })
}

@Test func firstBatchSoftwareUpdateEvidenceSurvivesOtherSelectionsButRequiresSameLocalVersion() {
    let a = LocalMASApp(bundlePath: "/Applications/A.app", bundleID: "example.a", marketingVersion: "1.0", masReceiptPresent: true)
    let b = LocalMASApp(bundlePath: "/Applications/B.app", bundleID: "example.b", marketingVersion: "1.0", masReceiptPresent: true)
    let changedA = LocalMASApp(bundlePath: a.bundlePath, bundleID: a.bundleID, marketingVersion: "2.0", masReceiptPresent: true)
    func remote(_ id: String) -> AppStoreRemoteEntry {
        AppStoreRemoteEntry(bundleID: id, version: "2.0", name: nil, seller: nil, minimumOSVersion: nil)
    }
    var store = AppListEvidence.Updates()
    store.record(.updateAvailable(local: a, remote: remote(a.bundleID), requirement: .unknown), selected: a)
    store.record(.selectedLocally(b), selected: b)
    store.record(.updateAvailable(local: b, remote: remote(b.bundleID), requirement: .unknown), selected: b)
    #expect(store.validated { $0.path == a.bundlePath ? a : b }.count == 2)
    #expect(store.validated { $0.path == a.bundlePath ? changedA : b } == [.init(path: b.bundlePath, bundleID: b.bundleID)])
    store.record(.unavailable(.noMatch), selected: b)
    #expect(store.validated { $0.path == a.bundlePath ? a : b } == [.init(path: a.bundlePath, bundleID: a.bundleID)])
}

@Test func firstBatchNetworkKeepsGapsAndUsesOneScale() throws {
    let data = Data("""
    {"network":[{"name":"en0","rx_rate_mbs":4,"tx_rate_mbs":0}],
     "network_history":{"rx_history":[1,0,4],"tx_history":[0,2,0]}}
    """.utf8)
    let detail = try JSONDecoder().decode(Snapshot.self, from: data).networkDetail
    let history = NetworkTrendSeries(detail.history)
    #expect(history.download == [1, nil, 4])
    #expect(history.upload == [nil, 2, nil])
    #expect(history.upperBound == 4)
    #expect(NetworkTrendSeries.segments(history.download) == [[0],[2]])
    let reads = NetworkTrendSeries(samples: [.from(detail), .from(nil), .from(detail)])
    #expect(reads.download == [4, nil, 4])
    #expect(reads.upload == [nil, nil, nil])
    let bounded = NetworkTrendSeries(samples: Array(repeating: .from(detail), count: NetworkTrendSeries.limit + 1))
    #expect(bounded.download.count == NetworkTrendSeries.limit)
}
