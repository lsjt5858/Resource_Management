import Foundation
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor @Suite struct MenuPanelMetricsTests {
    @Test func menuPanelMetricsReadsRealSnapshotFields() throws {
        let json = """
        {"gpu":[{"name":"Fixture GPU","usage":42}],
         "network":[{"name":"en0","rx_rate_mbs":1.5,"tx_rate_mbs":0.5}],
         "thermal":{"fan_speed":1800},
         "batteries":[{"percent":80,"status":"Charging","cycle_count":12}],
         "top_processes":[{"pid":42,"ppid":1,"name":"Demo","cpu":12,"memory":4}]}
        """
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
        let metrics = MenuPanelMetrics(snapshot: snapshot)
        #expect(metrics.gpuName == "Fixture GPU")
        #expect(metrics.gpuUsagePercent == 42)
        #expect(metrics.networkInterfaces.first?.name == "en0")
        #expect(metrics.networkInterfaces.first?.rxRateMBs == 1.5)
        #expect(metrics.fanRPM == 1800)
        #expect(metrics.batteryPercent == 80)
        #expect(metrics.batteryCycles == 12)
        #expect(metrics.batteryStatus == "Charging")
        #expect(metrics.processRows.first?.name == "Demo")
    }

    @Test func menuPanelMetricsKeepsMissingReadingsUnavailable() throws {
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data("{}".utf8))
        let metrics = MenuPanelMetrics(snapshot: snapshot)
        #expect(metrics.gpuUsagePercent == nil)
        #expect(metrics.networkInterfaces.isEmpty)
        #expect(metrics.fanRPM == nil)
        #expect(metrics.batteryPercent == nil)
        #expect(metrics.processRows.isEmpty)
        let empty = MenuPanelMetrics(snapshot: nil)
        #expect(empty.gpuName == nil && empty.networkInterfaces.isEmpty)
    }
}
