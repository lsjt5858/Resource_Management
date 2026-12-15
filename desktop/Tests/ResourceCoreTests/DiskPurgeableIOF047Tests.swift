import Foundation
import ResourceCore
import Testing

// F047 · 卷可清除字节与聚合读写速率解码。
// - purgeable 缺省、0 或大于剩余可用空间视为矛盾量，解码为 nil，不并入已用/空闲；
// - disk_io 缺整段为 nil；速率 0 无证据（首样本、复位或探针缺失），不判空闲，解码为 nil。

private func decodeSnapshot(_ json: String) throws -> Snapshot {
    try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
}

@Test func diskF047PurgeablePositiveIsRetained() throws {
    let snapshot = try decodeSnapshot(#"{"disks":[{"mount":"/","device":"disk3s1","used":280000000000,"total":494000000000,"used_percent":56.7,"purgeable":12000000000}]}"#)
    let disk = try #require(snapshot.disks?.first)
    #expect(disk.purgeable == 12_000_000_000)
}

@Test func diskF047PurgeableAboveFreeSpaceIsRejected() throws {
    // free = 494 - 280 = 214 MB; a 300 MB purgeable figure contradicts the
    // remaining space and must not be surfaced.
    let snapshot = try decodeSnapshot(#"{"disks":[{"mount":"/","device":"disk3s1","used":280,"total":494,"used_percent":56.7,"purgeable":300}]}"#)
    let disk = try #require(snapshot.disks?.first)
    #expect(disk.purgeable == nil)
}

@Test(arguments: [#"{"disks":[{"mount":"/","device":"disk3s1","used":280,"total":494,"used_percent":56.7}]}"#,
                 #"{"disks":[{"mount":"/","device":"disk3s1","used":280,"total":494,"used_percent":56.7,"purgeable":0}]}"#])
func diskF047PurgeableAbsentOrZeroStaysNil(_ json: String) throws {
    let snapshot = try decodeSnapshot(json)
    let disk = try #require(snapshot.disks?.first)
    #expect(disk.purgeable == nil)
}

@Test func diskF047MissingDiskIOSegmentStaysUnavailable() throws {
    let snapshot = try decodeSnapshot(#"{"disks":[]}"#)
    #expect(snapshot.diskIO == nil)
}

@Test func diskF047ZeroRatesAreNotEvidenceOfIdle() throws {
    let snapshot = try decodeSnapshot(#"{"disk_io":{"read_rate":0,"write_rate":0}}"#)
    let diskIO = try #require(snapshot.diskIO)
    #expect(diskIO.readRateMBs == nil)
    #expect(diskIO.writeRateMBs == nil)
}

@Test func diskF047PositiveRatesAreRetained() throws {
    let snapshot = try decodeSnapshot(#"{"disk_io":{"read_rate":2.5,"write_rate":1.25}}"#)
    let diskIO = try #require(snapshot.diskIO)
    #expect(diskIO.readRateMBs == 2.5)
    #expect(diskIO.writeRateMBs == 1.25)
}

@Test(arguments: [#"{"disk_io":{"read_rate":-1,"write_rate":1.25}}"#,
                 #"{"disk_io":{"read_rate":"2.5","write_rate":1.25}}"#])
func diskF047RejectsNegativeOrWrongTypeRates(_ json: String) throws {
    let snapshot = try decodeSnapshot(json)
    let diskIO = try #require(snapshot.diskIO)
    #expect(diskIO.readRateMBs == nil)
}
