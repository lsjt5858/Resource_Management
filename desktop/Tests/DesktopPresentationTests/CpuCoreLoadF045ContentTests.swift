import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

// F045 · 1/5/15 负载均值行展示判据。部分读数以「—」占位；三项均无读数时不出负载行，
// 不补 0 或「空闲」。行内仍不出现物理核心数、GPU 或频率。

private func evidence(for cpuJson: String?) throws -> CpuCoreEvidence {
    let snapshot: Snapshot
    if let cpuJson {
        snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(#"{"cpu":\#(cpuJson)}"#.utf8))
    } else {
        snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(#"{"memory":{"used_percent":32}}"#.utf8))
    }
    return CpuCoreEvidence(cpu: snapshot.cpu)
}

@Test func loadLineKeepsVerifiedOneFiveFifteen() throws {
    let evidence = try evidence(for: #"{"load1":1.2,"load5":0.8,"load15":0.4}"#)
    #expect(evidence.loadText == "负载 1/5/15：1.2 · 0.8 · 0.4")
    #expect(evidence.lines.last == "负载 1/5/15：1.2 · 0.8 · 0.4")
}

@Test func partialLoadMissingSlotShowsDash() throws {
    let evidence = try evidence(for: #"{"load1":1.2,"load15":0.4}"#)
    #expect(evidence.loadText == "负载 1/5/15：1.2 · — · 0.4")
}

@Test func noLoadReadingsOmitTheLoadLine() throws {
    let evidence = try evidence(for: #"{"usage":18,"logical_cpu":2}"#)
    #expect(evidence.loadText == nil)
    #expect(evidence.lines.allSatisfy { !$0.contains("负载") })
}

@Test func missingCpuSectionOmitsLoadRow() throws {
    let evidence = try evidence(for: nil)
    #expect(evidence.present == false)
    #expect(evidence.loadText == nil)
    #expect(evidence.lines.isEmpty)
}
