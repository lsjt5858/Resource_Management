import Foundation
import ResourceCore
import Testing

private func decodeCPU(_ fields: String) throws -> Snapshot.CPU {
    let json = #"{"cpu":{\#(fields)},"memory":{"used_percent":32}}"#
    let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
    #expect(snapshot.memory?.used_percent == 32)
    return try #require(snapshot.cpu)
}

@Test func cpuF045DecodesTierCountsWithoutAssociatingThemWithSamples() throws {
    let cpu = try decodeCPU("""
        "usage":36,"logical_cpu":4,"core_count":3,"p_core_count":2,"e_core_count":2,
        "per_core":[80,5,59,0],"per_core_estimated":false
        """)

    #expect(cpu.core_count == 3)
    #expect(cpu.logical_cpu == 4)
    #expect(cpu.p_core_count == 2)
    #expect(cpu.e_core_count == 2)
    #expect(cpu.per_core_estimated == false)
    #expect(cpu.usage == 36)
    #expect(cpu.per_core == [80, 5, 59, 0])
}

@Test(arguments: ["[0,0]", "[25,25]"])
func cpuF045PreservesFallbackMarkerForZeroAndNonzeroSamples(_ samples: String) throws {
    let cpu = try decodeCPU("""
        "logical_cpu":2,"core_count":2,"per_core":\(samples),"per_core_estimated":true
        """)

    #expect(cpu.per_core_estimated == true)
    #expect(cpu.per_core?.count == 2)
    #expect(cpu.core_count == 2)
    #expect(cpu.p_core_count == nil && cpu.e_core_count == nil)
}

@Test(arguments: ["", #","per_core_estimated":null,"core_count":null,"p_core_count":null,"e_core_count":null"#])
func cpuF045KeepsLegacyAndNullEvidenceUnknown(_ extra: String) throws {
    let cpu = try decodeCPU(#""usage":0,"logical_cpu":2,"per_core":[0,0]\#(extra)"#)

    #expect(cpu.usage == 0)
    #expect(cpu.logical_cpu == 2)
    #expect(cpu.per_core == [0, 0])
    #expect(cpu.per_core_estimated == nil)
    #expect(cpu.core_count == nil)
    #expect(cpu.p_core_count == nil && cpu.e_core_count == nil)
}

@Test func cpuF045ZeroValueGoStatusDoesNotProveTopology() throws {
    let cpu = try decodeCPU("""
        "usage":0,"logical_cpu":0,"core_count":0,"p_core_count":0,"e_core_count":0,
        "per_core":null,"per_core_estimated":false
        """)

    #expect(cpu.usage == 0)
    #expect(cpu.logical_cpu == 0)
    #expect(cpu.per_core == nil)
    #expect(cpu.per_core_estimated == false)
    #expect(cpu.core_count == nil)
    #expect(cpu.p_core_count == nil && cpu.e_core_count == nil)
}

@Test(arguments: [
    #""logical_cpu":4,"core_count":4,"p_core_count":2,"e_core_count":1"#,
    #""logical_cpu":4,"core_count":4,"p_core_count":3,"e_core_count":3"#,
    #""logical_cpu":4,"core_count":4,"p_core_count":4,"e_core_count":0"#,
    #""logical_cpu":4,"core_count":4,"p_core_count":5,"e_core_count":-1"#,
    #""logical_cpu":4,"core_count":4,"p_core_count":2"#,
    #""core_count":4,"p_core_count":2,"e_core_count":2"#,
    #""logical_cpu":0,"core_count":4,"p_core_count":2,"e_core_count":2"#,
    #""logical_cpu":4,"core_count":5,"p_core_count":2,"e_core_count":2"#,
    #""logical_cpu":4,"core_count":4,"p_core_count":\#(Int.max),"e_core_count":1"#
])
func cpuF045RejectsIncompleteOrContradictoryTierCounts(_ fields: String) throws {
    let cpu = try decodeCPU(fields + #","per_core":[2,3,4,5]"#)

    #expect(cpu.p_core_count == nil && cpu.e_core_count == nil)
    #expect(cpu.per_core == [2, 3, 4, 5])
}

@Test func cpuF045DoesNotInventPhysicalCountsOrUseSampleCountForTopology() throws {
    let cpu = try decodeCPU(#""logical_cpu":4,"p_core_count":3,"e_core_count":1,"per_core":[80,10]"#)

    #expect(cpu.core_count == nil)
    #expect(cpu.logical_cpu == 4)
    #expect(cpu.p_core_count == 3)
    #expect(cpu.e_core_count == 1)
    #expect(cpu.per_core == [80, 10])
}

@Test func cpuF045RejectsAnImpossiblePhysicalCount() throws {
    let cpu = try decodeCPU(#""logical_cpu":4,"core_count":5"#)

    #expect(cpu.logical_cpu == 4)
    #expect(cpu.core_count == nil)
}

@Test func cpuF045MalformedOptionalEvidenceDoesNotHideLegacyReadings() throws {
    let cpu = try decodeCPU("""
        "usage":18,"logical_cpu":2,"per_core":[0,36],"per_core_estimated":"false",
        "core_count":-1,"p_core_count":1.5,"e_core_count":1
        """)

    #expect(cpu.usage == 18)
    #expect(cpu.logical_cpu == 2)
    #expect(cpu.per_core == [0, 36])
    #expect(cpu.per_core_estimated == nil)
    #expect(cpu.core_count == nil)
    #expect(cpu.p_core_count == nil && cpu.e_core_count == nil)
}
