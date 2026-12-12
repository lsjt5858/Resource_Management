import Foundation
import ResourceCore
import Testing

@Test func statusDetailsDecodeFromSameSnapshotWithoutChangingExistingMetrics() throws {
    let data = Data(#"""
        {
          "health_score": 72,
          "cpu": {"usage": 40},
          "batteries": [{"percent": 0, "cycle_count": "not available"}],
          "thermal": {"battery_power": -10},
          "network": [{"name": "en0", "rx_rate_mbs": 0, "tx_rate_mbs": "not available"}, 9]
        }
        """#.utf8)
    let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
    #expect(snapshot.health_score == 72)
    #expect(snapshot.cpu?.usage == 40)
    #expect(snapshot.batteryEvidence.batteries?.first?.percent == 0)
    #expect(snapshot.batteryEvidence.batteries?.first?.cycleCount == nil)
    #expect(snapshot.batteryEvidence.power.direction == .charging)
    let interface = try #require(snapshot.networkDetail.interfaces?.first)
    #expect(interface.name == "en0")
    #expect(interface.rxRateMBs == 0)
    #expect(interface.txRateMBs == nil)
}

@Test func statusDetailsAcceptLegacyAndMalformedOptionalSections() throws {
    for data in [#"{"health_score":88}"#,
                 #"{"health_score":88,"batteries":{},"thermal":[],"network":true,"network_history":[]}"#] {
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(data.utf8))
        #expect(snapshot.health_score == 88)
        #expect(snapshot.batteryEvidence.batteries == nil)
        #expect(snapshot.batteryEvidence.power.direction == nil)
        #expect(!snapshot.networkDetail.hasEvidence)
    }
}
