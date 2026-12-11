import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

// F045 · CPU 证据子组件契约。离屏构建视图，不激活应用、不读取宿主指标；样例数据
// 与实测快照分开。组件只透传解码后已核验的估算标志与两级逻辑核心数，不补物理核心、
// GPU/频率，也不把逐核读数归入 P/E 档。

private func snapshot(_ cpuJson: String) throws -> Snapshot {
    try JSONDecoder().decode(Snapshot.self, from: Data("{\"cpu\":\(cpuJson)}".utf8))
}

@Suite struct CpuCoreEvidenceContentF045Tests {

    @MainActor
    @Test func readyEvidenceBuildsTierAndEstimateLines() throws {
        let snapshot = try snapshot(#"{"usage":36,"logical_cpu":8,"core_count":4,"p_core_count":6,"e_core_count":2,"per_core_estimated":false,"per_core":[80,5,59,0,12,30,4,70]}"#)
        let view = CpuCoreEvidenceContent(cpu: snapshot.cpu)

        #expect(view.evidence.estimate == .sampled)
        #expect(view.evidence.coreTiers == CpuCoreEvidence.Tiers(p: 6, e: 2))
        #expect(view.evidence.lines == ["分核：未走填充", "6 P 逻辑核心 · 2 E 逻辑核心"])
        let joined = view.evidence.lines.joined(separator: " ")
        #expect(joined.contains("物理") == false)
        #expect(joined.contains("GPU") == false)
        #expect(joined.contains("频率") == false)
        _ = view
    }

    @MainActor
    @Test func estimatedSampleMarksFallbackWithoutCertifyingCores() throws {
        let snapshot = try snapshot(#"{"logical_cpu":4,"p_core_count":2,"e_core_count":2,"per_core_estimated":true,"per_core":[0,0,0,0]}"#)
        let view = CpuCoreEvidenceContent(cpu: snapshot.cpu)

        #expect(view.evidence.estimate == .estimated)
        #expect(view.evidence.coreTiers == CpuCoreEvidence.Tiers(p: 2, e: 2))
        #expect(view.evidence.lines == ["分核：估算填充", "2 P 逻辑核心 · 2 E 逻辑核心"])
        _ = view
    }

    @MainActor
    @Test func legacySnapshotShowsUnknownWithoutInventingCounts() throws {
        let snapshot = try snapshot(#"{"usage":18,"logical_cpu":2,"per_core":[0,36]}"#)
        let view = CpuCoreEvidenceContent(cpu: snapshot.cpu)

        #expect(view.evidence.present == true)
        #expect(view.evidence.estimate == .unknown)
        #expect(view.evidence.coreTiers == nil)
        #expect(view.evidence.lines == ["分核：未核验"])
        _ = view
    }

    @MainActor
    @Test func missingCpuSectionBuildsEmptyEvidence() throws {
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(#"{"memory":{"used_percent":32}}"#.utf8))
        let view = CpuCoreEvidenceContent(cpu: snapshot.cpu)

        #expect(view.evidence.present == false)
        #expect(view.evidence.hasEvidence == false)
        #expect(view.evidence.lines.isEmpty)
        _ = view
    }
}
