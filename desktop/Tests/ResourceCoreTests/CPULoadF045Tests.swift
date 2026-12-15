import Foundation
import ResourceCore
import Testing

// F045 · 1/5/15 分钟负载均值解码。缺失字段、非有限值与负值归为 nil；
// 三项全零与采集失败占位无法区分，整体归为未核验，不据此断言系统空闲；
// 非全零三元组中的已核验 0 保留。

private func decodeCPU(_ fields: String) throws -> Snapshot.CPU {
    let json = #"{"cpu":{\#(fields)},"memory":{"used_percent":32}}"#
    let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
    return try #require(snapshot.cpu)
}

@Test func cpuF045LoadDecodesVerifiedOneFiveFifteen() throws {
    let cpu = try decodeCPU(#""load1":1.2,"load5":0.8,"load15":0.4"#)
    #expect(cpu.load1 == 1.2)
    #expect(cpu.load5 == 0.8)
    #expect(cpu.load15 == 0.4)
}

@Test func cpuF045AllZeroTripleIsUnverified() throws {
    let cpu = try decodeCPU(#""load1":0,"load5":0,"load15":0"#)
    #expect(cpu.load1 == nil)
    #expect(cpu.load5 == nil)
    #expect(cpu.load15 == nil)
}

@Test func cpuF045PartialZeroStaysInTriple() throws {
    let cpu = try decodeCPU(#""load1":0,"load5":0.8,"load15":0.4"#)
    #expect(cpu.load1 == 0)
    #expect(cpu.load5 == 0.8)
    #expect(cpu.load15 == 0.4)
}

@Test func cpuF045LoadMissingKeysStayNil() throws {
    let cpu = try decodeCPU(#""usage":18,"logical_cpu":2"#)
    #expect(cpu.load1 == nil)
    #expect(cpu.load5 == nil)
    #expect(cpu.load15 == nil)
}

@Test(arguments: [#""load1":-1.2"#, #""load5":true"#, #""load15":null"#])
func cpuF045LoadRejectsNegativeOrWrongType(_ field: String) throws {
    let cpu = try decodeCPU(field)
    #expect(cpu.load1 == nil)
    #expect(cpu.load5 == nil)
    #expect(cpu.load15 == nil)
}
