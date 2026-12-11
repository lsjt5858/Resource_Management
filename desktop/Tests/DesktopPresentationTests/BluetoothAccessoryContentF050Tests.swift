import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

// F050 · 配件电量展示判据。离屏构造视图，不激活应用、不读取宿主指标。
// 列表不可用 / 明确空列表 / 缺读数 / 真实 0% 分行呈现；整机与分量独立，
// 地址、序号等标签外字段不进入行数据。

private func snapshot(_ json: String) throws -> Snapshot {
    try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
}

private func decodeList(_ json: String) throws -> AccessoryBatteryList {
    AccessoryBatteryList(accessories: try snapshot(json).bluetooth)
}

@Suite struct BluetoothAccessoryContentF050Tests {

    @Test func unavailableListStaysDistinctFromEmpty() throws {
        for json in [#"{}"#, #"{"bluetooth":null}"#, #"{"bluetooth":{}}"#] {
            #expect(try decodeList(json) == .unavailable)
        }
        #expect(try decodeList(#"{"bluetooth":[]}"#) == .empty)
        #expect(try decodeList(#"{"bluetooth":[{"name":"No devices","connected":false,"battery":""}]}"#) == .empty)
    }

    @Test func multiComponentReadingsKeepWholeUnitAndPartsIndependent() throws {
        let list = try decodeList(#"""
            {"bluetooth":[
                {"name":"示例耳机","connected":true,"battery":"68%, Main 61%, Left 0%, Right 72%, Case 40%"},
                {"name":"示例键盘","connected":false,"battery":""}
            ]}
            """#)
        guard case .ready(let rows) = list else {
            #expect(Bool(false), "expected .ready, got \(list)")
            return
        }
        #expect(rows.count == 2)

        let headset = try #require(rows.first)
        #expect(headset.name == "示例耳机")
        #expect(headset.connection == .connected)
        guard case .readings(let readings) = headset.battery else {
            #expect(Bool(false), "headset must carry readings")
            return
        }
        #expect(readings.map(\.component) == [.device, .main, .left, .right, .chargingCase])
        #expect(readings.map(\.percent) == [68, 61, 0, 72, 40])
        // 左耳 0% 是真实读数，不能与缺读数混同。
        #expect(readings.first(where: { $0.component == .left })?.percent == 0)

        let keyboard = try #require(rows.last)
        #expect(keyboard.name == "示例键盘")
        #expect(keyboard.connection == .disconnected)
        #expect(keyboard.battery == .missingReading)
    }

    @Test func partialComponentReadingsAreNotCompletedFromWholeUnit() throws {
        let list = try decodeList(#"""
            {"bluetooth":[
                {"name":"单耳","connected":true,"battery":"Left 95%"},
                {"name":"充电盒","connected":false,"battery":"Case 45%"}
            ]}
            """#)
        guard case .ready(let rows) = list else {
            #expect(Bool(false), "expected .ready, got \(list)")
            return
        }
        let bud = try #require(rows.first)
        guard case .readings(let budReadings) = bud.battery else {
            #expect(Bool(false), "bud must carry a Left reading")
            return
        }
        #expect(budReadings.map(\.component) == [.left])
        #expect(budReadings.map(\.percent) == [95])

        let caseRow = try #require(rows.last)
        guard case .readings(let caseReadings) = caseRow.battery else {
            #expect(Bool(false), "case row must carry a Case reading")
            return
        }
        #expect(caseReadings.map(\.component) == [.chargingCase])
        #expect(caseReadings.map(\.percent) == [45])
    }

    @Test func unknownConnectionAndUnknownLabelsStayUnverified() throws {
        let list = try decodeList(#"""
            {"bluetooth":[
                {"name":"状态未知配件","battery":"Aux 30%, Secondary 40%"},
                {"name":"未知电量配件","connected":"yes","battery":"Left N/A, Right 0%"}
            ]}
            """#)
        guard case .ready(let rows) = list else {
            #expect(Bool(false), "expected .ready, got \(list)")
            return
        }
        #expect(rows[0].connection == .unknown)
        // 标签外分量不进入读数；整行没有可核验读数。
        #expect(rows[0].battery == .missingReading)
        #expect(rows[1].connection == .unknown)
        guard case .readings(let readings) = rows[1].battery else {
            #expect(Bool(false), "Right 0% must survive")
            return
        }
        #expect(readings.map(\.component) == [.right])
        #expect(readings.map(\.percent) == [0])
    }

    @Test func addressAndSerialFieldsNeverReachRowName() throws {
        let list = try decodeList(#"""
            {"bluetooth":[
                {"name":"示例鼠标","connected":true,"battery":"50%",
                 "address":"02:00:00:00:00:04","serial_number":"FIXTURE-PRIVATE"}
            ]}
            """#)
        guard case .ready(let rows) = list else {
            #expect(Bool(false), "expected .ready, got \(list)")
            return
        }
        let row = try #require(rows.first)
        #expect(row.name == "示例鼠标")
        #expect(!row.name.contains("02:00") && !row.name.contains("FIXTURE"))
    }

    @MainActor @Test func viewBuildsForEveryStateWithoutHostRead() throws {
        let unavailable = BluetoothAccessoryContent(accessories: nil)
        let empty = BluetoothAccessoryContent(accessories: [])
        let sample = try snapshot(#"{"bluetooth":[{"name":"示例耳机","connected":true,"battery":"68%, Left 0%, Case 40%"}]}"#)
        let ready = BluetoothAccessoryContent(accessories: sample.bluetooth)
        _ = unavailable
        _ = empty
        _ = ready
    }
}
