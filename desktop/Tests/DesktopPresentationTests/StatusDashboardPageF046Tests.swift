import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

// F046 · 内存与交换空间。已核验零、探针失败/旧版未标记、数据矛盾必须显式区分；
// 压力 normal / warn / critical / 未知互不折叠。不启动应用、不读宿主目录。

private func memory(for json: String) throws -> Snapshot.Memory? {
    let snapshot = try JSONDecoder().decode(
        Snapshot.self, from: Data("{\"memory\":\(json)}".utf8)
    )
    return snapshot.memory
}

@Suite struct StatusDashboardPageF046Tests {

    // MARK: - 交换空间

    @Test func swapVerifiedNonzeroRendersBytes() throws {
        let mem = try memory(for: """
        {"swap_used":20975124480,"swap_total":21474836480,"swap_available":true}
        """)
        let summary = MemorySwapSummary(memory: mem)
        guard case .bytes(let text) = summary else {
            #expect(Bool(false), "expected .bytes, got \(summary)")
            return
        }
        #expect(text.hasPrefix("交换"))
    }

    @Test func swapVerifiedZeroIsDistinctFromUnavailable() throws {
        let mem = try memory(for: """
        {"swap_used":0,"swap_total":0,"swap_available":true}
        """)
        let summary = MemorySwapSummary(memory: mem)
        #expect(summary == MemorySwapSummary.verifiedZero)
        #expect(summary.text == "交换 0 B / 0 B")
    }

    @Test func failedSwapProbeIsUnavailableEvenWithBytes() throws {
        let mem = try memory(for: """
        {"swap_used":20975124480,"swap_total":21474836480,"swap_available":false}
        """)
        #expect(MemorySwapSummary(memory: mem) == MemorySwapSummary.unavailable)
    }

    @Test func legacyUnmarkedFieldsStayUnavailableEvenWithBytes() throws {
        // 旧版 schema 不带 swap_available：零字节不可信，非零也不能按已核验展示。
        let mem = try memory(for: """
        {"swap_used":20975124480,"swap_total":21474836480}
        """)
        #expect(MemorySwapSummary(memory: mem) == MemorySwapSummary.unavailable)
    }

    @Test func legacyUnmarkedZeroBytesStayUnavailable() throws {
        let mem = try memory(for: """
        {"swap_used":0,"swap_total":0}
        """)
        #expect(MemorySwapSummary(memory: mem) == MemorySwapSummary.unavailable)
    }

    @Test func swapUsedAboveTotalIsUnavailable() throws {
        let mem = try memory(for: """
        {"swap_used":32212254720,"swap_total":21474836480,"swap_available":true}
        """)
        #expect(MemorySwapSummary(memory: mem) == MemorySwapSummary.unavailable)
    }

    @Test func swapTypeAnomalyDecodesAsNilAndStaysUnavailable() throws {
        let mem = try memory(for: """
        {"swap_used":"20 GB","swap_total":21474836480,"swap_available":true}
        """)
        #expect(MemorySwapSummary(memory: mem) == MemorySwapSummary.unavailable)
    }

    @Test func missingMemorySnapshotStaysUnavailable() throws {
        #expect(MemorySwapSummary(memory: nil) == MemorySwapSummary.unavailable)
    }

    // MARK: - 内存压力

    @Test func pressureLevelsAreDistinct() throws {
        let normal = try memory(for: "{\"pressure\":\"normal\"}")
        #expect(MemoryPressureSummary(memory: normal) == MemoryPressureSummary.normal)
        #expect(MemoryPressureSummary(memory: normal).text == "压力：正常")

        let warn = try memory(for: "{\"pressure\":\"warn\"}")
        #expect(MemoryPressureSummary(memory: warn) == MemoryPressureSummary.warn)
        #expect(MemoryPressureSummary(memory: warn).text == "压力：偏高")

        let critical = try memory(for: "{\"pressure\":\"critical\"}")
        #expect(MemoryPressureSummary(memory: critical) == MemoryPressureSummary.critical)
        #expect(MemoryPressureSummary(memory: critical).text == "压力：紧急")
    }

    @Test func pressureEmptyAbsentAndUnknownLevelStayUnknown() throws {
        for json in ["{\"pressure\":\"\"}", "{}", "{\"pressure\":\"3\"}"] {
            let mem = try memory(for: json)
            let summary = MemoryPressureSummary(memory: mem)
            #expect(summary == MemoryPressureSummary.unknown)
            #expect(summary.text == "压力：未核验")
        }
        #expect(MemoryPressureSummary(memory: nil) == MemoryPressureSummary.unknown)
    }
}
