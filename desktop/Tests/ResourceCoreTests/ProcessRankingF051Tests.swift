import Foundation
import ResourceCore
import Testing

@Test func f051ReadOnlyStatusCarriesTheProcessRanking() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("resource-f051-fixture-\(UUID())")
    try FileManager.default.createDirectory(at: root.appendingPathComponent("bin"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = root.appendingPathComponent("bin/status-go")
    let script = """
        #!/bin/sh
        test "$#" = 1 && test "$1" = --json && test "$MOLE_TEST_NO_AUTH" = 1 || exit 90
        printf '%s' '{"health_score":84,"top_processes":[{"pid":51,"ppid":1,"name":"Sample Worker","cpu":101.5,"memory":1.25,"memory_bytes":4096}],"process_collected_at":"2026-12-11T10:25:12.123456789+08:00","process_stale":false}'
        """
    try script.write(to: executable, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)

    let snapshot = try await ReadOnlyCLI(root: root).status()
    #expect(snapshot.health_score == 84)
    let ranking = snapshot.processRanking
    let row = try #require(ranking.rows?.first)
    #expect(row.pid == 51)
    #expect(row.name == "Sample Worker")
    #expect(row.cpuPercent == 101.5)
    #expect(row.memoryPercent == 1.25)
    #expect(row.residentMemoryBytes == 4096)
    #expect(ranking.freshness == .fresh)
    let date = try #require(ranking.collectedAt)
    #expect(abs(date.timeIntervalSince1970 - 1_796_955_912.123_456_7) < 0.000_001)
}

private func ranking(_ json: String) throws -> ProcessRanking {
    try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8)).processRanking
}

@Test(arguments: ["{}", #"{"top_processes":null}"#, #"{"top_processes":{}}"#,
                  #"{"top_processes":[null,9,{"pid":0},{"pid":"51"},{"pid":2147483648}]}"#])
func f051UnavailableListStaysUnavailable(_ json: String) throws {
    let list = try ranking(json)
    #expect(list.rows == nil)
    #expect(list.rows(matching: "51") == nil)
    #expect(list.collectedAt == nil)
    #expect(list.freshness == .unknown)
}

@Test func f051EmptyListIsNotAnUnavailableList() throws {
    let list = try ranking(#"{"top_processes":[],"process_collected_at":"2026-12-11T02:21:00Z","process_stale":false}"#)
    #expect(list.rows?.isEmpty == true)
    #expect(list.rows(matching: "worker")?.isEmpty == true)
    #expect(list.collectedAt == Date(timeIntervalSince1970: 1_796_955_660))
    #expect(list.freshness == .fresh)

    let nullList = try ranking(#"{"top_processes":null,"process_stale":false}"#)
    #expect(nullList.rows == nil)
    #expect(nullList.collectedAt == nil)
    #expect(nullList.freshness == .fresh)
}

@Test func f051MalformedRowsAndMetricsDegradeIndependently() throws {
    let json = """
        {"health_score":84,"cpu":{"usage":32},"disk_io":{"read_rate":2},
         "top_processes":[
            null, "noise", {"pid":-51,"cpu":4}, {"pid":7.5},
            {"pid":51,"ppid":1,"name":42,"cpu":0,"memory":"15","memory_bytes":8192},
            {"pid":52,"ppid":1,"name":"Sample Worker","cpu":1e9999,"memory":0,"memory_bytes":-1},
            {"pid":53,"ppid":1,"name":"Sample Helper","cpu":-2,"memory":-5,"memory_bytes":0},
            {"pid":54,"cpu":15,"memory":101,"memory_bytes":18446744073709551616},
            {"pid":55,"cpu":null}
         ]}
        """
    let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
    let rows = try #require(snapshot.processRanking.rows)
    #expect(snapshot.health_score == 84)
    #expect(snapshot.cpu?.usage == 32)
    try #require(rows.map(\.pid) == [51, 52, 53, 54, 55])
    #expect(rows.map(\.name) == [nil, "Sample Worker", "Sample Helper", nil, nil])
    #expect(rows.map(\.cpuPercent) == [0, nil, nil, 15, nil])
    #expect(rows.map(\.memoryPercent) == [nil, 0, nil, nil, nil])
    #expect(rows.map(\.residentMemoryBytes) == [8192, nil, 0, nil, nil])
}

@Test func f051FullProcessesPreferTheCompleteListAndFallBackToTopProcesses() throws {
    let full = try ranking(#"""
        {"top_processes":[{"pid":1,"ppid":0,"name":"Top"}],
         "processes":[{"pid":1,"ppid":0,"name":"Top"},{"pid":2,"ppid":1,"name":"Second"},{"pid":3,"ppid":1,"name":"Third"}]}
        """#)
    #expect(full.rows?.map(\.pid) == [1, 2, 3])
    #expect(full.rows(matching: "Third")?.map(\.pid) == [3])

    let empty = try ranking(#"{"top_processes":[{"pid":1,"ppid":0,"name":"Top"}],"processes":[]}"#)
    #expect(empty.rows?.isEmpty == true)

    let missing = try ranking(#"{"top_processes":[{"pid":1,"ppid":0,"name":"Top"}]}"#)
    #expect(missing.rows?.map(\.pid) == [1])

    let malformed = try ranking(#"{"top_processes":[{"pid":1,"ppid":0,"name":"Top"}],"processes":{"pid":2}}"#)
    #expect(malformed.rows?.map(\.pid) == [1])

    let mixed = try ranking(#"""
        {"processes":[null,{"pid":0},{"pid":"7"},{"pid":8,"ppid":1,"name":"Worker"},{"pid":9,"ppid":1,"command":"secret"}]}
        """#)
    #expect(mixed.rows?.map(\.pid) == [8, 9])
    #expect(mixed.rows?.map(\.name) == ["Worker", nil])
    #expect(mixed.rows(matching: "secret")?.isEmpty == true)
}

@Test func f051SearchUsesOnlyNameOrExactPIDAndKeepsCLIOrder() throws {
    let list = try ranking(#"""
        {"top_processes":[
           {"pid":51,"ppid":1,"name":"Sample Worker","cpu":105,"memory":0.2},
           {"pid":510,"ppid":1,"name":"Sample Support","cpu":9,"memory":1.5},
           {"pid":42,"ppid":1,"name":"Sample worker helper","cpu":2,"memory":9}]}
        """#)
    #expect(list.rows(matching: " \n ")?.map(\.pid) == [51, 510, 42])
    #expect(list.rows(matching: "  WoRkEr ")?.map(\.pid) == [51, 42])
    #expect(list.rows(matching: " 51\n")?.map(\.pid) == [51])
    #expect(list.rows(matching: "5")?.isEmpty == true)
    #expect(list.rows(matching: "not in the list")?.isEmpty == true)
    #expect(list.freshness == .unknown)
}

@Test func f051NamesRequireCommEvidenceAndCannotExposePathsOrArgv() throws {
    let primary = try ranking(#"""
        {"zombie_parents_complete":true,"top_processes":[
           {"pid":1,"ppid":0,"name":"System Worker","command":"/example/private/argv-only"},
           {"pid":52,"ppid":1,"name":"/example/private/path token","command":"argv-only"},
           {"pid":53,"ppid":1,"name":"with\ncontrol"},
           {"pid":54,"ppid":1,"command":"argv-only"}]}
        """#)
    #expect(primary.rows?.map(\.name) == ["System Worker", nil, nil, nil])
    #expect(primary.rows(matching: "private")?.isEmpty == true)
    #expect(primary.rows(matching: "argv-only")?.isEmpty == true)
    #expect(primary.rows(matching: "52")?.map(\.pid) == [52])

    let fallback = try ranking(#"""
        {"zombie_parents_complete":false,"top_processes":[
           {"pid":51,"ppid":0,"name":"argv-only","command":"/example/bin/program --input /example/argv-only","cpu":8}]}
        """#)
    #expect(fallback.rows?.first?.name == nil)
    #expect(fallback.rows(matching: "argv-only")?.isEmpty == true)
    #expect(fallback.rows(matching: "51")?.first?.cpuPercent == 8)

    let legacy = try ranking(#"{"top_processes":[{"pid":51,"name":"unverified","cpu":3}]}"#)
    #expect(legacy.rows?.first?.name == nil)
    #expect(legacy.rows(matching: "51")?.first?.cpuPercent == 3)
}

@Test func f051StaleRowsKeepTheirOwnTimestampAndDoNotBorrowTheStatusTimestamp() throws {
    let snapshotTime = "2026-12-11T02:30:00Z"
    let stale = try ranking(#"""
        {"collected_at":"\#(snapshotTime)","process_collected_at":"2026-12-11T02:21:00Z","process_stale":true,
         "top_processes":[{"pid":51,"ppid":1,"name":"Sample Worker","cpu":3}]}
        """#)
    #expect(stale.freshness == .stale)
    #expect(stale.collectedAt == Date(timeIntervalSince1970: 1_796_955_660))
    #expect(stale.rows(matching: "Worker")?.map(\.pid) == [51])

    let invalidDate = try ranking(#"{"collected_at":"\#(snapshotTime)","process_collected_at":"2026-12-11T02:21:00Z suffix","process_stale":true}"#)
    #expect(invalidDate.collectedAt == nil)
    #expect(invalidDate.freshness == .stale)
    let invalidStale = try ranking(#"{"process_collected_at":"2026-12-11T02:21:00Z","process_stale":"false"}"#)
    #expect(invalidStale.collectedAt == stale.collectedAt)
    #expect(invalidStale.freshness == .unknown)
}

@Test func f051ImpossibleCalendarDateDoesNotBecomeASampleTime() throws {
    let list = try ranking(#"{"process_collected_at":"2026-02-30T02:21:00Z","process_stale":true}"#)
    #expect(list.collectedAt == nil)
    #expect(list.freshness == .stale)
}

private let f051LiveCheckout = ProcessInfo.processInfo.environment["RESOURCE_F051_STATUS_CHECKOUT"]

@Test(.enabled(if: f051LiveCheckout != nil, "Requires a temporarily built status-go"))
func f051LiveStatusDecodesProcessRanking() async throws {
    guard let directory = f051LiveCheckout else { return }
    let snapshot = try await ReadOnlyCLI(root: URL(fileURLWithPath: directory)).status()
    let list = snapshot.processRanking
    let rows = list.rows ?? []
    let hasSampleTime = list.collectedAt != nil
    let hasVerifiedName = rows.contains { $0.name != nil }
    let cpuValues = rows.compactMap(\.cpuPercent)
    let orderedByCPU = !cpuValues.isEmpty && cpuValues == cpuValues.sorted(by: >)
    let canFindFirstPID = rows.first.map { row in
        list.rows(matching: String(row.pid))?.first?.pid == row.pid
    } == true
    // Keep real process contents out of Swift Testing's assertion diagnostics.
    #expect(!rows.isEmpty)
    #expect(hasSampleTime)
    #expect(list.freshness == .fresh)
    #expect(hasVerifiedName)
    #expect(orderedByCPU)
    #expect(canFindFirstPID)
}
