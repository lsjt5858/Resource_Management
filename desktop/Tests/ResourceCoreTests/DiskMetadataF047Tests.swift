import Foundation
import ResourceCore
import Testing

// F047 · 卷元数据解码（external / smart_status / fstype）。
// 这些字段在既有 Go JSON 合同中已存在，桌面模型本轮只做解码，不接可见行；
// 缺字段、空串或错类型保持 nil，不把缺失的 external 标记当作内置盘结论。

private func decodeDisks(_ json: String) throws -> [Snapshot.Disk] {
    let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
    return try #require(snapshot.disks)
}

@Test func diskF047MetadataRetainsPublishedValues() throws {
    let disks = try decodeDisks(
        #"{"disks":[{"mount":"/","device":"disk3s3s1","used":280000000000,"total":494000000000,"fstype":"apfs","external":false,"smart_status":"verified"}]}"#)
    let disk = try #require(disks.first)
    #expect(disk.fstype == "apfs")
    #expect(disk.external == false)
    #expect(disk.smartStatus == "verified")
}

@Test func diskF047ExternalFlagIsRetained() throws {
    let disks = try decodeDisks(
        #"{"disks":[{"mount":"/Volumes/Ext","device":"disk4s1","used":1000000,"total":100000000,"fstype":"apfs","external":true,"smart_status":"unknown"}]}"#)
    let disk = try #require(disks.first)
    #expect(disk.external == true)
    #expect(disk.smartStatus == "unknown")
}

@Test func diskF047EmptyStringsStayNilButValidBoolRetained() throws {
    let disks = try decodeDisks(
        #"{"disks":[{"mount":"/","device":"disk3s1","used":280,"total":494,"fstype":"","external":false,"smart_status":""}]}"#)
    let disk = try #require(disks.first)
    #expect(disk.fstype == nil)
    #expect(disk.external == false)
    #expect(disk.smartStatus == nil)
}

@Test func diskF047WrongTypeMetadataStaysNil() throws {
    let disks = try decodeDisks(
        #"{"disks":[{"mount":"/","device":"disk3s1","used":280,"total":494,"fstype":12,"external":"no","smart_status":null}]}"#)
    let disk = try #require(disks.first)
    #expect(disk.fstype == nil)
    #expect(disk.external == nil)
    #expect(disk.smartStatus == nil)
}

@Test func diskF047FreeAndAvailableDecodeIndependently() throws {
    let disks = try decodeDisks(
        #"{"disks":[{"mount":"/","device":"disk3s1","used":280000000000,"total":494000000000,"free":200000000000,"available":214000000000,"purgeable":14000000000}]}"#)
    let disk = try #require(disks.first)
    #expect(disk.free == 200_000_000_000)
    #expect(disk.available == 214_000_000_000)
    #expect(disk.purgeable == 14_000_000_000)
}

@Test func diskF047MissingFreeAndAvailableStayNilWithoutEstimate() throws {
    let disks = try decodeDisks(
        #"{"disks":[{"mount":"/","device":"disk3s1","used":280000000000,"total":494000000000}]}"#)
    let disk = try #require(disks.first)
    #expect(disk.free == nil)
    #expect(disk.available == nil)
}

@Test func diskF047AvailableBeyondTotalIsRejected() throws {
    let disks = try decodeDisks(
        #"{"disks":[{"mount":"/","device":"disk3s1","used":280,"total":494,"available":500}]}"#)
    let disk = try #require(disks.first)
    #expect(disk.available == nil)
}
