import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

// F046 · 压缩内存。ok 的非零与已核验零都按 verified；unavailable 是明确采集失败，
// missing/overflow 各自区分；旧版未标记、状态缺失、合同异常与缺快照一律 unverified。
// 不启动应用、不读宿主目录。

private func memory(for json: String) throws -> Snapshot.Memory? {
    let snapshot = try JSONDecoder().decode(
        Snapshot.self, from: Data("{\"memory\":\(json)}".utf8)
    )
    return snapshot.memory
}

@Suite struct MemoryCompressionSummaryF046Tests {

    @Test func verifiedNonzeroRendersBinaryUnits() throws {
        let mem = try memory(for: """
        {"compressed_bytes":14892015616,"compression_status":"ok"}
        """)
        let summary = MemoryCompressionSummary(memory: mem)
        guard case .verified(let bytes) = summary else {
            #expect(Bool(false), "expected .verified, got \(summary)")
            return
        }
        #expect(bytes == 14892015616)
        #expect(summary.text.hasPrefix("压缩 "))
        #expect(summary.text.contains("GiB"))
        #expect(!summary.text.contains("GB"))
    }

    @Test func verifiedZeroIsDistinctFromUnverified() throws {
        let mem = try memory(for: """
        {"compressed_bytes":0,"compression_status":"ok"}
        """)
        let summary = MemoryCompressionSummary(memory: mem)
        #expect(summary == .verified(0))
        #expect(summary.text == "压缩 0 B")
    }

    @Test func smallValueUsesKiB() throws {
        let mem = try memory(for: """
        {"compressed_bytes":2048,"compression_status":"ok"}
        """)
        let summary = MemoryCompressionSummary(memory: mem)
        #expect(summary.text == "压缩 2.0 KiB")
    }

    @Test func explicitUnavailableIsCollectionFailure() throws {
        let mem = try memory(for: """
        {"compressed_bytes":14892015616,"compression_status":"unavailable"}
        """)
        let summary = MemoryCompressionSummary(memory: mem)
        #expect(summary == .unavailable)
        #expect(summary.text == "压缩：采集失败")
    }

    @Test func missingAndOverflowStayDistinct() throws {
        let missing = try memory(for: """
        {"compression_status":"missing"}
        """)
        #expect(MemoryCompressionSummary(memory: missing) == .missing)
        #expect(MemoryCompressionSummary(memory: missing).text == "压缩：缺计数")

        let overflow = try memory(for: """
        {"compression_status":"overflow"}
        """)
        #expect(MemoryCompressionSummary(memory: overflow) == .overflow)
        #expect(MemoryCompressionSummary(memory: overflow).text == "压缩：溢出")
    }

    @Test func legacyUnmarkedFieldsStayUnverifiedEvenWithBytes() throws {
        // 旧版 schema 不带 compression_status：字节不可信，不能按已核验展示。
        let mem = try memory(for: """
        {"compressed_bytes":14892015616}
        """)
        let summary = MemoryCompressionSummary(memory: mem)
        #expect(summary == .unverified)
        #expect(summary.text == "压缩：未核验")
    }

    @Test func emptyOrUnknownStatusStaysUnverified() throws {
        for status in ["", "unknown", "stale"] {
            let mem = try memory(for: "{\"compressed_bytes\":14892015616,\"compression_status\":\"\(status)\"}")
            #expect(MemoryCompressionSummary(memory: mem) == .unverified)
        }
    }

    @Test func statusOkWithoutBytesStaysUnverified() throws {
        let mem = try memory(for: """
        {"compression_status":"ok"}
        """)
        #expect(MemoryCompressionSummary(memory: mem) == .unverified)
    }

    @Test func typeAnomalyDecodesAsNilAndStaysUnverified() throws {
        let mem = try memory(for: """
        {"compressed_bytes":"14 GB","compression_status":"ok"}
        """)
        #expect(MemoryCompressionSummary(memory: mem) == .unverified)
    }

    @Test func missingSnapshotStaysUnverified() throws {
        #expect(MemoryCompressionSummary(memory: nil) == .unverified)
    }

    @Test func UInt64MaxRendersWithoutClampingToInt64() throws {
        let huge = UInt64.max
        let mem = try memory(for: """
        {"compressed_bytes":\(huge),"compression_status":"ok"}
        """)
        let summary = MemoryCompressionSummary(memory: mem)
        guard case .verified(let bytes) = summary else {
            #expect(Bool(false), "expected .verified, got \(summary)")
            return
        }
        #expect(bytes == huge)
        #expect(summary.text.contains("EiB"))
        // 与被钳制到 Int64.max 的格式化结果必须不同。
        #expect(summary.text != DashboardFormat.bytes(UInt64(Int64.max)))
    }
}
