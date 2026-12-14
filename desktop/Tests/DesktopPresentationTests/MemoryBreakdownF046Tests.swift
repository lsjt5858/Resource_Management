import Foundation
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor @Test func memoryBreakdownPreservesZeroAndRejectsEachBadFieldIndependently() throws {
    func snapshot(_ raw: String) throws -> Snapshot.Memory? {
        try JSONDecoder().decode(Snapshot.self, from: Data("{\"memory\":\(raw)}".utf8)).memory
    }
    let first = try snapshot(#"{"total":16384,"wired_bytes":0,"app_estimate_bytes":16385,"pressure":"warn","swap_available":true,"swap_used":0,"swap_total":0}"#)
    #expect(first?.wired_bytes == 0 && first?.app_estimate_bytes == nil)
    #expect(first?.pressure == "warn" && first?.swap_used == 0)
    #expect(!MemoryBreakdownF046(memory: first).wiredText.contains("未核实"))
    #expect(MemoryBreakdownF046(memory: first).appText.contains("未核实"))
    let second = try snapshot(#"{"total":16384,"wired_bytes":"bad","app_estimate_bytes":16384,"pressure":"critical","compression_status":"ok","compressed_bytes":0}"#)
    #expect(second?.wired_bytes == nil && second?.app_estimate_bytes == 16384)
    #expect(second?.compressed_bytes == 0 && second?.pressure == "critical")
    let legacy = try snapshot(#"{"total":16384,"used_percent":90,"pressure":"normal"}"#)
    #expect(legacy?.wired_bytes == nil && legacy?.app_estimate_bytes == nil)
    #expect(legacy?.used_percent == 90 && legacy?.pressure == "normal")
}
