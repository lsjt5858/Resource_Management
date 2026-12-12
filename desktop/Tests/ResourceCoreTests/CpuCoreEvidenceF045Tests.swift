import Foundation
import ResourceCore
import Testing

// F045 · CPU 证据模型判据。解码层已完成一致性检查；这里核对估算标志分类、两级逻辑
// 核心数成对保留/丢弃，以及证据行不出现物理核心数、GPU、频率或逐核档位归属。
// 不按数组位置推断核心；Go 的 core_count 可能回退到运行时逻辑数，不作为物理数展示。

private func evidence(_ cpuFields: String) throws -> CpuCoreEvidence {
    let json = #"{"cpu":{\#(cpuFields)},"memory":{"used_percent":32}}"#
    let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
    return CpuCoreEvidence(cpu: snapshot.cpu)
}

@Test func f045EstimatedMarkerClassifiesAsFilledSample() throws {
    let evidence = try evidence(#""logical_cpu":4,"core_count":3,"p_core_count":2,"e_core_count":2,"per_core_estimated":true,"per_core":[80,5,59,0]"#)

    #expect(evidence.estimate == .estimated)
    #expect(evidence.coreTiers == CpuCoreEvidence.Tiers(p: 2, e: 2))
    #expect(evidence.lines == ["分核：估算填充", "2 P 逻辑核心 · 2 E 逻辑核心"])
}

@Test func f045SampledMarkerDoesNotCertifyTheSample() throws {
    let evidence = try evidence(#""logical_cpu":2,"per_core_estimated":false,"per_core":[12,40]"#)

    #expect(evidence.estimate == .sampled)
    #expect(evidence.estimate != .estimated)
    #expect(evidence.lines == ["分核：未走填充"])
    #expect(evidence.coreTiers == nil)
}

@Test(arguments: [
    "",
    #","per_core_estimated":null"#,
    #","per_core_estimated":"false""#
])
func f045MissingOrMalformedMarkerStaysUnknown(_ extra: String) throws {
    let evidence = try evidence(#""logical_cpu":2,"per_core":[0,0]\#(extra)"#)

    #expect(evidence.estimate == .unknown)
    #expect(evidence.lines == ["分核：未核验"])
}

@Test func f045LegacySnapshotStillPresentsWithoutInventingTopology() throws {
    let evidence = try evidence(#""usage":18,"logical_cpu":2,"per_core":[0,36]"#)

    #expect(evidence.present == true)
    #expect(evidence.estimate == .unknown)
    #expect(evidence.pCores == nil && evidence.eCores == nil)
    #expect(evidence.coreTiers == nil)
    #expect(evidence.lines == ["分核：未核验"])
}

@Test func f045MissingWholeCpuSnapshotYieldsNoEvidenceLines() throws {
    let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(#"{"memory":{"used_percent":32}}"#.utf8))
    let evidence = CpuCoreEvidence(cpu: snapshot.cpu)

    #expect(evidence.present == false)
    #expect(evidence.hasEvidence == false)
    #expect(evidence.lines.isEmpty)
}

@Test func f045TiersAreDroppedTogetherWhenTotalDoesNotMatchLogical() throws {
    // p+e=3 ≠ logical 4：两级同时丢弃；core_count 即使存在也不按物理核心展示。
    let evidence = try evidence(#""logical_cpu":4,"core_count":5,"p_core_count":2,"e_core_count":1,"per_core":[2,3,4,5]"#)

    #expect(evidence.pCores == nil && evidence.eCores == nil)
    #expect(evidence.coreTiers == nil)
    #expect(evidence.lines == ["分核：未核验"])
    #expect(evidence.lines.contains("P 逻辑核心") == false)
}

@Test func f045CoreCountAloneIsNotPresentedAsPhysicalCores() throws {
    let evidence = try evidence(#""logical_cpu":4,"core_count":3,"per_core_estimated":false,"per_core":[1,2,3,4]"#)

    #expect(evidence.pCores == nil && evidence.eCores == nil)
    #expect(evidence.lines == ["分核：未走填充"])
    let joined = evidence.lines.joined(separator: " ")
    #expect(joined.contains("物理") == false)
}

@Test func f045EvidenceDoesNotDependOnPerCoreArrayOrder() throws {
    let first = try evidence(#""logical_cpu":4,"core_count":3,"p_core_count":2,"e_core_count":2,"per_core":[90,1,1,0]"#)
    let second = try evidence(#""logical_cpu":4,"core_count":3,"p_core_count":2,"e_core_count":2,"per_core":[0,1,1,90]"#)

    #expect(first.estimate == second.estimate)
    #expect(first.pCores == second.pCores)
    #expect(first.eCores == second.eCores)
    #expect(first.coreTiers == second.coreTiers)
    #expect(first.lines == second.lines)
}

@Test func f045EvidenceLinesNeverClaimPhysicalGpuOrFrequency() throws {
    let evidence = try evidence(#""logical_cpu":8,"core_count":4,"p_core_count":6,"e_core_count":2,"per_core_estimated":false"#)

    let joined = evidence.lines.joined(separator: " ")
    #expect(joined.contains("物理") == false)
    #expect(joined.contains("GPU") == false)
    #expect(joined.contains("频率") == false)
    #expect(joined.contains("GHz") == false)
    #expect(evidence.coreTiers == CpuCoreEvidence.Tiers(p: 6, e: 2))
    #expect(evidence.lines == ["分核：未走填充", "6 P 逻辑核心 · 2 E 逻辑核心"])
}
