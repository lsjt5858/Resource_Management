import Foundation
import ResourceCore
import Testing

private func alertSnapshot(_ fragment: String) throws -> Snapshot {
    try JSONDecoder().decode(Snapshot.self, from: Data(fragment.utf8))
}

@Test(arguments: [
    (300_000_000_000 as UInt64, 270_000_000_000 as UInt64, false), // Exactly 10% and 30 GB
    (400_000_000_000, 370_000_000_000, false), // Below 10%, exactly 30 GB
    (200_000_000_000, 180_000_000_000, false), // Exactly 10%, below 30 GB
    (200_000_000_000, 180_000_000_001, true),
    (100, 100, true), (0, 0, false), (100, 101, false),
    (UInt64.max, UInt64.max - 1, true)
])
func f070RequireBothStrictDiskThresholds(_ input: (UInt64, UInt64, Bool)) throws {
    let (total, used, warn) = input
    let snapshot = try alertSnapshot("""
        {"disks":[{"mount":"/","device":"sample","used":\(used),"total":\(total)}]}
        """)
    let alerts = SnapshotAlertsF070(snapshot: snapshot)
    #expect((alerts.rootRemainingBytes != nil) == warn)
    if warn { #expect(alerts.rootRemainingBytes == total - used) }
}

@Test func f070MissingOrConflictingRootDoesNotReportDiskWarning() throws {
    for raw in [
        #"{}"#,
        #"{"disks":[{"mount":"/Volumes/Sample","device":"sample","used":999,"total":1000}]}"#,
        #"{"disks":[{"mount":"/","device":"a","used":999,"total":1000},{"mount":"/","device":"b","used":0,"total":2000}]}"#
    ] {
        #expect(SnapshotAlertsF070(snapshot: try alertSnapshot(raw)).rootRemainingBytes == nil)
    }
}

@Test func f070WarnsOnlyForConnectedAccessoriesAndExplicitLowComponents() throws {
    let snapshot = try alertSnapshot(#"""
        {"bluetooth":[{"name":"Earbuds","connected":true,"battery":"55%, Left 0%, Right 20%, Case 19%"},
                      {"name":"Disconnected","connected":false,"battery":"0%"},
                      {"name":"Unknown","battery":"0%"},
                      {"name":"Old keyboard","connected":true,"battery":""}]}
        """#)
    let alerts = SnapshotAlertsF070(snapshot: snapshot)
    #expect(alerts.accessories.map(\.name) == ["Earbuds"])
    #expect(alerts.accessories.first?.readings.map(\.component) == [.left, .chargingCase])
    #expect(alerts.accessories.first?.readings.map(\.percent) == [0, 19])
}
