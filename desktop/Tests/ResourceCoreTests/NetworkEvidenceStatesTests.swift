import Foundation
@testable import ResourceCore

#if !MOLE_MEMORY_CHECK
import Testing
@Test func networkEvidenceStatesRetainCompatibility() throws { try checkNetworkEvidenceStates() }
#endif

func checkNetworkEvidenceStates() throws {
    enum Failure: Error { case missing, empty, dropped, retained, history }
    func detail(_ json: String) throws -> NetworkDetail {
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
        return snapshot.networkDetail
    }
    for json in ["{}", #"{"network":null}"#, #"{"network":false}"#] {
        let d = try detail(json)
        guard d.interfaces == nil, d.interfaceListState == .unavailable,
              d.listedInterfaceCount == nil, d.droppedInterfaceCount == nil,
              d.historyState == .missingSegment else { throw Failure.missing }
    }
    let empty = try detail(#"{"network":[],"network_history":{"rx_history":[],"tx_history":[]}}"#)
    guard empty.interfaces == [], empty.hasEvidence, empty.interfaceListState == .empty,
          empty.listedInterfaceCount == 0, empty.droppedInterfaceCount == 0, empty.historyState == .empty else { throw Failure.empty }
    let dropped = try detail(#"{"network":[null,42,{}, {"name":"en\n0"}]}"#)
    guard dropped.interfaces == nil, dropped.interfaceListState == .allDropped,
          dropped.listedInterfaceCount == 4, dropped.droppedInterfaceCount == 4 else { throw Failure.dropped }
    let mixed = try detail(#"{"network":[null,{"name":"en0","rx_rate_mbs":0,"tx_rate_mbs":-1,"ip":"203.0.113.9"},{"name":"en1"}],"network_history":{"rx_history":[0],"tx_history":[0]}}"#)
    guard mixed.interfaceListState == .retained, mixed.listedInterfaceCount == 3, mixed.droppedInterfaceCount == 1,
          mixed.interfaces?.map(\.name) == ["en0", "en1"], mixed.interfaces?.first?.rxRateMBs == 0,
          mixed.interfaces?.first?.txRateMBs == nil, !String(reflecting: mixed).contains("203.0.113.9"),
          mixed.history?.rx == [0], mixed.history?.tx == [0], mixed.historyState == .paired else { throw Failure.retained }
    for (body, state): (String, NetworkDetail.HistoryState) in [
        (#"{"rx_history":[1]}"#, .missingSide),
        (#"{"rx_history":[],"tx_history":[1]}"#, .unpaired),
        (#"{"rx_history":[1,null],"tx_history":[1,2]}"#, .malformedPoint),
        (#"{"rx_history":[1,2],"tx_history":[1,-2]}"#, .malformedPoint)
    ] {
        let d = try detail("{\"network_history\":\(body)}")
        guard d.historyState == state, d.history == nil else { throw Failure.history }
    }
}
