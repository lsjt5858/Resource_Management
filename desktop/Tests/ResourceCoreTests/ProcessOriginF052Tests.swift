import Foundation
import ResourceCore
import Testing

@Suite struct ProcessOriginF052Tests {
    @Test func linksParentsFromTheSameRankingEvenWhenTheFilterHidesThem() throws {
        let ranking = try sample(#"""
            [{"pid":51,"ppid":42,"name":"Fixture Worker"},
             {"pid":42,"ppid":1,"name":"Fixture Parent"},
             {"pid":1,"ppid":0,"name":"Fixture Root"}]
            """#)
        let shown = ranking.displayedIndices(matching: " worker ")
        #expect(shown == [0])
        let selection = ProcessOriginF052.Selection(ranking: ranking, rowIndex: 0)
        let index = try #require(selection.visibleIndex(in: ranking, among: shown))
        let origin = try #require(ProcessOriginF052(ranking: ranking, rowIndex: index))
        #expect(origin.parentPID == 42)
        #expect(origin.ancestors.map(\.pid) == [42, 1])
        #expect(origin.ancestors.map(\.name) == ["Fixture Parent", "Fixture Root"])
        #expect(origin.end == .recordedZero)

        let root = try #require(ProcessOriginF052(ranking: ranking, rowIndex: 2))
        #expect(root.parentPID == 0)
        #expect(root.ancestors.isEmpty)
        #expect(root.end == .recordedZero)
    }

    @Test func showsRecordedPIDWithoutAttributingAnOutOfListParent() throws {
        let ranking = try sample(#"""
            [{"pid":51,"ppid":42,"name":"Fixture Worker"},
             {"pid":100},{"pid":101},{"pid":102},{"pid":103},
             {"pid":104,"ppid":1,"name":"Fixture Tail"}]
            """#)
        #expect(ranking.displayedIndices(matching: "42").isEmpty)
        #expect(ProcessOriginF052(ranking: ranking, rowIndex: 6) == nil)
        let origin = try #require(ProcessOriginF052(ranking: ranking, rowIndex: 0))
        #expect(origin.parentPID == 42)
        #expect(origin.ancestors.isEmpty)
        #expect(origin.end == .outsideRanking(42))
        let tail = try #require(ProcessOriginF052(ranking: ranking, rowIndex: 5))
        #expect(tail.parentPID == 1)
        #expect(tail.end == .outsideRanking(1))
    }

    @Test func stopsAtUnreportedParentWithoutUsingCommandOrAnUnsafeName() throws {
        let ranking = try sample(#"""
            [{"pid":51,"ppid":42,"name":"Fixture Worker"},
             {"pid":42,"name":"/fixture/private-path","command":"fixture --private-token"}]
            """#)
        let origin = try #require(ProcessOriginF052(ranking: ranking, rowIndex: 0))
        #expect(origin.parentPID == 42)
        #expect(origin.ancestors.map(\.pid) == [42])
        #expect(origin.ancestors.map(\.name) == [nil])
        #expect(origin.end == .parentUnavailable)
    }

    @Test(arguments: ["0", "-1", "null", #""42""#, "2147483648", "3.5"])
    func doesNotTreatFallbackZeroOrAnInvalidParentAsEvidence(ppid: String) throws {
        let ranking = try sample(#"[{"pid":51,"ppid":\#(ppid),"name":"unverified"}]"#, parentsComplete: false)
        let origin = try #require(ProcessOriginF052(ranking: ranking, rowIndex: 0))
        #expect(origin.parentPID == nil)
        #expect(origin.ancestors.isEmpty)
        #expect(origin.end == .parentUnavailable)
    }

    @Test func acceptsPositiveParentEvidenceWithAnIncompleteZombieSummary() throws {
        let ranking = try sample(#"[{"pid":51,"ppid":42},{"pid":42,"ppid":0}]"#, parentsComplete: false)
        let origin = try #require(ProcessOriginF052(ranking: ranking, rowIndex: 0))
        #expect(origin.parentPID == 42)
        #expect(origin.ancestors.map(\.pid) == [42])
        #expect(origin.end == .parentUnavailable)
    }

    @Test(arguments: [
        (#""process_stale":true,"process_collected_at":"2026-12-11T02:21:00Z","#, ProcessOriginF052.End.staleSample),
        (#""process_collected_at":"2026-12-11T02:21:00Z","#, .unverifiedSample),
        (#""process_stale":"false","process_collected_at":"2026-12-11T02:21:00Z","#, .unverifiedSample),
        (#""process_stale":false,"#, .unverifiedSample),
        (#""process_stale":false,"process_collected_at":"invalid","#, .unverifiedSample)
    ])
    func declinesAttributionWhenSampleFreshnessOrTimeCannotBeVerified(metadata: String, reason: ProcessOriginF052.End) throws {
        let ranking = try decode(#"""
            {\#(metadata) "collected_at":"2026-12-11T02:21:00Z",
             "top_processes":[{"pid":51,"ppid":42},{"pid":42,"ppid":1,"name":"Fixture Parent"}]}
            """#)
        let origin = try #require(ProcessOriginF052(ranking: ranking, rowIndex: 0))
        #expect(origin.parentPID == nil)
        #expect(origin.ancestors.isEmpty)
        #expect(origin.end == reason)
    }

    @Test func rejectsAmbiguousPIDMatchesAnywhereInTheList() throws {
        let ranking = try sample(#"""
            [{"pid":51,"ppid":42,"name":"Fixture Worker"},
             {"pid":42,"ppid":1,"name":"Fixture Parent"},
             {"pid":51,"ppid":13,"name":"Fixture Duplicate Worker"},
             {"pid":11},{"pid":99,"ppid":42},
             {"pid":42,"ppid":1,"name":"Fixture Duplicate Parent"}]
            """#)
        let child = try #require(ProcessOriginF052(ranking: ranking, rowIndex: 0))
        #expect(child.parentPID == nil)
        #expect(child.ancestors.isEmpty)
        #expect(child.end == .ambiguousProcess)

        let origin = try #require(ProcessOriginF052(ranking: ranking, rowIndex: 4))
        #expect(origin.parentPID == 42)
        #expect(origin.ancestors.isEmpty)
        #expect(origin.end == .ambiguousParent(42))
    }

    @Test func stopsBeforeRepeatingAPIDInSelfAndMultiRowCycles() throws {
        let ranking = try sample(#"[{"pid":51,"ppid":42},{"pid":42,"ppid":51},{"pid":77,"ppid":77}]"#)
        let cycle = try #require(ProcessOriginF052(ranking: ranking, rowIndex: 0))
        #expect(cycle.parentPID == 42)
        #expect(cycle.ancestors.map(\.pid) == [42])
        #expect(cycle.end == .cycle)

        let selfCycle = try #require(ProcessOriginF052(ranking: ranking, rowIndex: 2))
        #expect(selfCycle.parentPID == 77)
        #expect(selfCycle.ancestors.isEmpty)
        #expect(selfCycle.end == .cycle)
    }

    @Test func capsTheChainEvenWhenMoreParentsAreInTheRanking() throws {
        let ranking = try sample(#"""
            [{"pid":51,"ppid":42},{"pid":42,"ppid":30},{"pid":30,"ppid":20},
             {"pid":20,"ppid":1},{"pid":1,"ppid":0}]
            """#)
        let origin = try #require(ProcessOriginF052(ranking: ranking, rowIndex: 0))
        #expect(origin.ancestors.map(\.pid) == [42, 30, 20])
        #expect(origin.end == .depthLimit)

        let exact = try #require(ProcessOriginF052(ranking: ranking, rowIndex: 1))
        #expect(exact.ancestors.map(\.pid) == [30, 20, 1])
        #expect(exact.end == .recordedZero)
    }

    @Test func selectionKeepsItsRankWhenFilteredAndNeverCarriesToAnotherSnapshot() throws {
        let rows = #"""
            [{"pid":51,"ppid":11,"name":"Fixture Worker"},
             {"pid":510,"ppid":12,"name":"Fixture Helper"},
             {"pid":52,"ppid":13,"name":"Fixture Worker Two"}]
            """#
        let ranking = try sample(rows)
        let replacement = try sample(rows)
        let selection = ProcessOriginF052.Selection(ranking: ranking, rowIndex: 2)
        #expect(ranking.displayedIndices(matching: "WORKER") == [0, 2])
        let matching = ranking.displayedIndices(matching: " 52 ")
        #expect(selection.visibleIndex(in: ranking, among: matching) == 2)
        #expect(selection.visibleIndex(in: ranking, among: ranking.displayedIndices(matching: "51")) == nil)
        #expect(selection.visibleIndex(in: replacement, among: matching) == nil)
        #expect(selection.visibleIndex(in: nil, among: matching) == nil)
    }

    private func sample(_ rows: String, parentsComplete: Bool = true) throws -> ProcessRanking {
        try decode(#"""
            {"process_stale":false,"process_collected_at":"2026-12-11T02:21:00Z",
             "zombie_parents_complete":\#(parentsComplete),"top_processes":\#(rows)}
            """#)
    }

    private func decode(_ json: String) throws -> ProcessRanking {
        try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8)).processRanking
    }
}
