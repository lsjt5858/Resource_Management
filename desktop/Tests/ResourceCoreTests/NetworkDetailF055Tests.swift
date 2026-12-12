import Foundation
import ResourceCore
#if !MOLE_MEMORY_CHECK
import Testing
#endif

private func f055Detail(_ json: String) throws -> NetworkDetail {
    try JSONDecoder().decode(NetworkDetail.self, from: Data(json.utf8))
}

#if !MOLE_MEMORY_CHECK
@Test func f055CarriesInterfaceRowsAndHistoryAndKeepsZeroRates() throws {
    // 夹具为合成数据；`ip`、`proxy` 按首版边界不解码、不保留。
    let detail = try f055Detail(#"""
        {
          "health_score": 84,
          "network": [
            {"name":"en0","rx_rate_mbs":12.5,"tx_rate_mbs":3.2,"ip":"192.168.1.10"},
            {"name":"utun1","rx_rate_mbs":0,"tx_rate_mbs":0}
          ],
          "network_history": {"rx_history":[1.0,0,2.5],"tx_history":[0.5,0,1.25]},
          "proxy": {"enabled":true,"type":"HTTP","host":"127.0.0.1:7890"}
        }
        """#)

    let interfaces = try #require(detail.interfaces)
    try #require(interfaces.count == 2)
    #expect(interfaces[0].name == "en0")
    #expect(interfaces[0].rxRateMBs == 12.5)
    #expect(interfaces[0].txRateMBs == 3.2)
    // 冷启动 / priming / 计数器失败都可能双零；零是采集端读数，不判作空闲。
    #expect(interfaces[1].name == "utun1")
    #expect(interfaces[1].rxRateMBs == 0.0)
    #expect(interfaces[1].txRateMBs == 0.0)

    let history = try #require(detail.history)
    #expect(history.rx == [1.0, 0.0, 2.5])
    #expect(history.tx == [0.5, 0.0, 1.25])
    #expect(detail.hasEvidence == true)
}

@Test(arguments: [
    #"{}"#,
    #"{"network":null}"#,
    #"{"network":{}}"#,
    #"{"network":"en0"}"#,
    #"{"network":[null,7,{"name":42},{"name":"  "},{"name":"en0\n0"}]}"#,
])
func f055UnavailableListStaysUnavailable(_ json: String) throws {
    let detail = try f055Detail(json)
    #expect(detail.interfaces == nil)
    #expect(detail.hasEvidence == false)
}

@Test func f055ExplicitEmptyListStaysEmpty() throws {
    let detail = try f055Detail(#"{"network":[]}"#)
    #expect(detail.interfaces?.isEmpty == true)
}

@Test func f055MalformedRowsDegradeIndependentlyAndInvalidRatesBecomeNil() throws {
    let detail = try f055Detail(#"""
        {"network":[
          null, 7, {"name":42}, {"name":"   "}, {"name":"en0\n0"},
          {"name":"en0","rx_rate_mbs":-1,"tx_rate_mbs":"fast"},
          {"name":"en1","rx_rate_mbs":null},
          {"name":"en2"}
        ]}
        """#)
    let interfaces = try #require(detail.interfaces)
    try #require(interfaces.map(\.name) == ["en0", "en1", "en2"])
    #expect(interfaces[0].rxRateMBs == nil)
    #expect(interfaces[0].txRateMBs == nil)
    #expect(interfaces[1].rxRateMBs == nil)
    #expect(interfaces[1].txRateMBs == nil)
    #expect(interfaces[2].rxRateMBs == nil)
    #expect(interfaces[2].txRateMBs == nil)
}

@Test func f055ValidPairedHistoryKeepsBothSides() throws {
    let detail = try f055Detail(#"""
        {"network_history":{"rx_history":[3.0,0,1.5],"tx_history":[0.5,0,2.0]}}
        """#)
    let history = try #require(detail.history)
    #expect(history.rx == [3.0, 0.0, 1.5])
    #expect(history.tx == [0.5, 0.0, 2.0])

    // 单个有效点（含双零）也算有效历史。
    let single = try f055Detail(#"{"network_history":{"rx_history":[0],"tx_history":[0]}}"#)
    let singleHistory = try #require(single.history)
    #expect(singleHistory.rx == [0.0])
    #expect(singleHistory.tx == [0.0])
}

@Test(arguments: [
    // 两侧长度不一致，时刻无法配对。
    #"{"network_history":{"rx_history":[3.0,1.5],"tx_history":[]}}"#,
    #"{"network_history":{"rx_history":[3.0],"tx_history":[1.0,2.0]}}"#,
    // 任一侧存在无效元素（字符串、负值、null）。
    #"{"network_history":{"rx_history":[3.0,"x"],"tx_history":[1.0,2.0]}}"#,
    #"{"network_history":{"rx_history":[3.0,-2],"tx_history":[1.0,2.0]}}"#,
    #"{"network_history":{"rx_history":[3.0,null],"tx_history":[1.0,2.0]}}"#,
    #"{"network_history":{"rx_history":[3.0],"tx_history":"fast"}}"#,
    // 缺一侧序列。
    #"{"network_history":{"rx_history":[1.0]}}"#,
    // 两侧都没有有效点。
    #"{"network_history":{"rx_history":[],"tx_history":[]}}"#,
])
func f055UnpairedOrInvalidHistoryStaysNil(_ json: String) throws {
    let detail = try f055Detail(json)
    #expect(detail.history == nil)
}

@Test(arguments: [
    #"{}"#,
    #"{"network_history":null}"#,
    #"{"network_history":[]}"#,
    #"{"network_history":"on"}"#,
    #"{"network_history":{}}"#,
])
func f055MissingHistoryStaysNil(_ json: String) throws {
    let detail = try f055Detail(json)
    #expect(detail.history == nil)
}

@Test func f055HasEvidenceFollowsInterfacesAndHistory() throws {
    let interfacesOnly = try f055Detail(#"{"network":[{"name":"en0","rx_rate_mbs":1,"tx_rate_mbs":2}]}"#)
    #expect(interfacesOnly.interfaces != nil)
    #expect(interfacesOnly.hasEvidence == true)

    let historyOnly = try f055Detail(#"{"network_history":{"rx_history":[1],"tx_history":[2]}}"#)
    #expect(historyOnly.interfaces == nil)
    #expect(historyOnly.hasEvidence == true)

    let emptyHistoryOnly = try f055Detail(#"{"network_history":{}}"#)
    #expect(emptyHistoryOnly.history == nil)
    #expect(emptyHistoryOnly.hasEvidence == false)

    let none = try f055Detail(#"{}"#)
    #expect(none.hasEvidence == false)
}

@Test func f055ModelExposesNoPrivacyFields() throws { try checkNetworkPrivacyF055() }
#endif

func checkNetworkPrivacyF055() throws {
    enum Failure: Error { case storageContract, privacy, snapshotCoexistence }
    let json = #"""
        {"health_score":84,
         "network":[{"name":"en0","rx_rate_mbs":1,"tx_rate_mbs":2,"ip":"203.0.113.8","mac":"00:11:22:33:44:55","ssid":"Fixture Wi-Fi"}],
         "network_history":{"rx_history":[1],"tx_history":[2]},
         "proxy":{"enabled":true,"type":"SOCKS","host":"127.0.0.1:1080"}
        }
        """#
    let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
    let detail = snapshot.networkDetail
    guard snapshot.health_score == 84, detail.interfaces?.first?.rxRateMBs == 1,
          detail.history?.tx == [2] else { throw Failure.snapshotCoexistence }
    func labels<T>(_ item: T) -> Set<String> { Set(Mirror(reflecting: item).children.compactMap(\.label)) }
    guard let row = detail.interfaces?.first, let history = detail.history,
          labels(detail) == ["interfaces", "history", "interfaceListState", "listedInterfaceCount", "droppedInterfaceCount", "historyState"],
          labels(row) == ["name", "rxRateMBs", "txRateMBs"], labels(history) == ["rx", "tx"] else {
        throw Failure.storageContract
    }
    let rendered = String(reflecting: detail)
    guard !["203.0.113.8", "00:11:22:33:44:55", "Fixture Wi-Fi", "127.0.0.1:1080"].contains(where: rendered.contains) else {
        throw Failure.privacy
    }
}
