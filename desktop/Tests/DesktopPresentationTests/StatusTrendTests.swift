import Foundation
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@Suite struct StatusTrendTests {
    private func snapshot(_ json: String) throws -> Snapshot {
        try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
    }

    @Test func trendStoreRecordsFiniteInRangeSamplesAndBoundsHistory() throws {
        var store = StatusTrendStore()
        store.record(try snapshot(#"""
            {"cpu":{"usage":40},"gpu":[{"usage":20}],
             "memory":{"used_percent":60,"used":1,"total":2},
             "batteries":[{"percent":80,"status":"charged"}],
             "network":[{"name":"en0","rx_rate_mbs":1,"tx_rate_mbs":0.5}],
             "network_history":{"rx_history":[0.8,1.2],"tx_history":[0.2,0.4]}}
            """#))
        store.record(try snapshot(#"""
            {"cpu":{"usage":50},"gpu":[{"usage":30}],
             "memory":{"used_percent":70,"used":1,"total":2},
             "batteries":[{"percent":81,"status":"charged"}],
             "network":[{"name":"en0","rx_rate_mbs":1,"tx_rate_mbs":0.5}],
             "network_history":{"rx_history":[1.4],"tx_history":[0.6]}}
            """#))
        #expect(store.gpu == [20, 30])
        #expect(store.memory == [60, 70])
        #expect(store.battery == [80, 81])
        #expect(store.rx == [1.2, 1.4])
        #expect(store.tx == [0.4, 0.6])

        // Missing/out-of-range telemetry is skipped rather than recorded as zero.
        store.record(try snapshot(#"{"gpu":[{"usage":150}],"memory":{"used_percent":-1}}"#))
        store.record(nil)
        #expect(store.gpu == [20, 30])
        #expect(store.memory == [60, 70])

        var bounded = StatusTrendStore()
        for value in 1...50 {
            bounded.record(try snapshot(#"{"memory":{"used_percent":\#(value)}}"#))
        }
        #expect(bounded.memory.count == StatusTrendStore.limit)
        #expect(bounded.memory.first == 15 && bounded.memory.last == 50)
    }

    @Test func chartGeometryNormalizesBoundedFlatAndInvalidSeries() {
        #expect(CardTrendGeometry.normalized([0, 50, 100], range: 0...100) == [0, 0.5, 1])
        #expect(CardTrendGeometry.normalized([120, -10], range: 0...100) == [1, 0])
        #expect(CardTrendGeometry.normalized([10, 20, 30]) == [0, 0.5, 1])
        #expect(CardTrendGeometry.normalized([5, 5, 5]) == [0.5, 0.5, 0.5])
        #expect(CardTrendGeometry.normalized([]) == [])
        #expect(CardTrendGeometry.normalized([Double.nan, .infinity]) == [])
        #expect(CardTrendGeometry.sharedMaximum([[0.2, 1.5], [2.0]]) == 2.0)
    }

    @Test func previewTrendsAreDeterministicAroundFixtureValues() throws {
        let fixture = try snapshot(#"""
            {"cpu":{"usage":32},"gpu":[{"usage":3}],"memory":{"used_percent":77},
             "batteries":[{"percent":100,"status":"charged"}],
             "disks":[{"mount":"/","device":"d","used":1,"total":2,"used_percent":46}],
             "network":[{"name":"en0","rx_rate_mbs":1,"tx_rate_mbs":0.5}],
             "network_history":{"rx_history":[0.5,1.2],"tx_history":[0.2,0.3]}}
            """#)
        let first = StatusTrendStore.preview(fixture)
        let second = StatusTrendStore.preview(fixture)
        #expect(first == second)
        #expect(first.gpu.count == 24 && first.memory.count == 24 && first.battery.count == 24)
        #expect(first.rx == [0.5, 1.2] && first.tx == [0.2, 0.3])
        // Preview samples stay inside percentage bounds without turning into real history.
        #expect(first.memory.allSatisfy { (0...100).contains($0) })
    }
}
