import Foundation
import ResourceCore
@testable import ResourceManagement
import Testing

@Suite struct NetworkAggregateRatesF054Tests {
    private let locale = Locale(identifier: "en_US_POSIX")

    private func rates(_ json: String) throws -> NetworkAggregateRates {
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
        return NetworkAggregateRates(snapshot: snapshot, locale: locale)
    }

    @Test func oneShotStatusUsesTheProducerAggregateWithoutAddingAdapterRates() throws {
        // A routed tunnel and its carrier can both appear in `network`. The Go
        // history already accounts for their overlap; its first point can be
        // positive because the one-shot collector primes its counters first.
        let result = try rates(#"""
            {
              "network": [
                {"name":"utun4","rx_rate_mbs":0.5,"tx_rate_mbs":2.5,"ip":""},
                {"name":"en0","rx_rate_mbs":5,"tx_rate_mbs":9,"ip":""}
              ],
              "network_history":{"rx_history":[0.5],"tx_history":[2.5]}
            }
            """#)
        #expect(result.downloadText == "512 KiB/s")
        #expect(result.uploadText == "2.5 MiB/s")
    }

    @Test func latestZeroIsAmbiguousAndDoesNotReuseAnOlderNonzeroRate() throws {
        let result = try rates(#"""
            {
              "network":[{"name":"en0","rx_rate_mbs":0,"tx_rate_mbs":1.25,"ip":""}],
              "network_history":{"rx_history":[8,0],"tx_history":[12,1.25]}
            }
            """#)
        #expect(result.downloadText == "未知")
        #expect(result.uploadText == "1.25 MiB/s")
    }

    @Test func smallPositiveRateDoesNotRoundToZero() throws {
        let result = try rates(#"""
            {
              "network":[{"name":"en0","rx_rate_mbs":9.5367431640625e-10,"tx_rate_mbs":0,"ip":""}],
              "network_history":{"rx_history":[9.5367431640625e-10],"tx_history":[0]}
            }
            """#)
        #expect(result.downloadText == "<0.01 B/s")
        #expect(result.uploadText == "未知")
    }

    @Test(arguments: [
        #"{}"#,
        #"{"network":null,"network_history":{"rx_history":[0],"tx_history":[0]}}"#,
        #"{"network":[],"network_history":{"rx_history":[1],"tx_history":[2]}}"#,
        #"{"network":[{"name":"en0","rx_rate_mbs":0,"tx_rate_mbs":0,"ip":""}],"network_history":{"rx_history":[0],"tx_history":[0]}}"#,
        #"{"network":[{"name":"en0","rx_rate_mbs":1,"tx_rate_mbs":2,"ip":""}]}"#,
        #"{"network":[{"name":"en0","bytes_recv":1048576,"bytes_sent":2097152}]}"#,
        #"{"network":[{"name":"en0","rx_rate_mbs":1,"tx_rate_mbs":2,"ip":""}],"network_history":{"rx_history":[1],"tx_history":[3,2]}}"#,
        #"{"network":[{"name":"en0","rx_rate_mbs":1,"tx_rate_mbs":2,"ip":""}],"network_history":{"rx_history":[1],"tx_history":[-2]}}"#,
    ])
    func insufficientEvidenceNeverBecomesARate(_ json: String) throws {
        let result = try rates(json)
        #expect(result.downloadText == "未知")
        #expect(result.uploadText == "未知")
    }

    @Test func missingSnapshotHasNoReadings() {
        let result = NetworkAggregateRates(snapshot: nil, locale: locale)
        #expect(result.downloadText == "未知")
        #expect(result.uploadText == "未知")
    }
}
