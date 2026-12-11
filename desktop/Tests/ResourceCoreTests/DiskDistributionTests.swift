import Foundation
import Testing
@testable import ResourceCore

// F037 · 目录结果分布分组。独立 fixtures：只解码条目 JSON，不访问宿主目录、
// 不读取日期，不递归子目录。

private func decodeEntries(_ json: String) throws -> [DiskReport.Entry] {
    try JSONDecoder().decode([DiskReport.Entry].self, from: Data(json.utf8))
}

private func entryJSON(_ name: String, _ path: String, _ status: String, _ size: Int64, _ isDir: Bool, mtime: String? = nil) -> String {
    var body = "\"name\":\"\(name)\",\"path\":\"\(path)\",\"scan_status\":\"\(status)\",\"size\":\(size),\"is_dir\":\(isDir)"
    if let mtime { body += ",\"modified_at\":\"\(mtime)\"" }
    return "{\(body)}"
}

@Suite struct DiskDistributionTests {

    @Test func completeEntriesLandInMutuallyExclusiveSizeBuckets() throws {
        let json = "[" + [
            entryJSON("empty.txt", "/x/empty.txt", "complete", 0, false),
            entryJSON("tiny.bin", "/x/tiny.bin", "complete", 500, false),
            entryJSON("five-k.dat", "/x/five-k.dat", "complete", 5120, false),
            entryJSON("fifty-k.dat", "/x/fifty-k.dat", "complete", 51200, false),
            entryJSON("five-hundred-k.dat", "/x/fifty-h.dat", "complete", 512_000, false),
            entryJSON("five-m.dat", "/x/five-m.dat", "complete", 5_242_880, false),
            entryJSON("fifty-m.dat", "/x/fifty-m.dat", "complete", 52_428_800, false),
            entryJSON("huge.bin", "/x/huge.bin", "complete", 209_715_200, false),
            entryJSON("folder", "/x/folder", "complete", 4096, true)
        ].joined(separator: ",") + "]"
        let distribution = try DiskDistribution(entries: decodeEntries(json))

        #expect(distribution.complete.count == 9)
        #expect(distribution.partial.isEmpty)
        #expect(distribution.unavailable.isEmpty)
        #expect(distribution.unknown.isEmpty)

        let buckets = distribution.sizeBuckets
        #expect(buckets.map(\.count) == [1, 1, 2, 1, 1, 1, 1, 1])
        #expect(buckets[0].bytes == 0)
        #expect(buckets[1].bytes == 500)
        #expect(buckets[2].bytes == 5120 + 4096)
        #expect(buckets[3].bytes == 51200)
        #expect(buckets[4].bytes == 512_000)
        #expect(buckets[5].bytes == 5_242_880)
        #expect(buckets[6].bytes == 52_428_800)
        #expect(buckets[7].bytes == 209_715_200)
        // 目录的 CLI 汇总占用与文件实测分列，不重复计入桶外。
        #expect(distribution.measuredBytes == 500 + 5120 + 51200 + 512_000 + 5_242_880 + 52_428_800 + 209_715_200 + 4096)
        #expect(distribution.directoryCount == 1)
        #expect(distribution.fileCount == 8)
        #expect(distribution.directoryMeasuredBytes == 4096)
    }

    @Test func partialEntriesKeepLowerBoundOutsidePreciseBuckets() throws {
        let json = "[" + [
            entryJSON("partial.log", "/x/partial.log", "partial", 3000, false),
            entryJSON("partial-dir", "/x/partial-dir", "partial", 8192, true)
        ].joined(separator: ",") + "]"
        let distribution = try DiskDistribution(entries: decodeEntries(json))

        #expect(distribution.partial.count == 2)
        #expect(distribution.complete.isEmpty)
        #expect(distribution.sizeBuckets.allSatisfy { $0.count == 0 && $0.bytes == 0 })
        #expect(distribution.measuredBytes == 0)
        #expect(distribution.partialLowerBoundBytes == 11_192)
        #expect(distribution.partial.allSatisfy { $0.size != nil && $0.size ?? 0 > 0 })
    }

    @Test func unavailableAndUnknownAreNotCoercedToZero() throws {
        let json = "[" + [
            entryJSON("restricted", "/x/restricted", "unavailable", 0, true),
            entryJSON("mystery", "/x/mystery", "weird-status", 0, false),
            entryJSON("negative", "/x/negative", "complete", -1, false),
            entryJSON("partial-empty", "/x/partial-empty", "partial", 0, false)
        ].joined(separator: ",") + "]"
        let distribution = try DiskDistribution(entries: decodeEntries(json))

        #expect(distribution.unavailable.count == 1)
        #expect(distribution.unknown.count == 2)
        // 缺少正向下界的 partial 仍保留部分读取语义，不转入 unknown。
        #expect(distribution.partial.count == 1)
        #expect(distribution.complete.isEmpty)
        #expect(distribution.sizeBuckets.allSatisfy { $0.count == 0 })
        #expect(distribution.measuredBytes == 0)
        #expect(distribution.partialLowerBoundBytes == 0)
        #expect(distribution.unavailable.allSatisfy { $0.size == nil })
        #expect(distribution.unknown.allSatisfy { $0.size == nil })
        #expect(distribution.partial.allSatisfy { $0.measurement == .partial && $0.size == nil })
    }

    @Test func extensionsAreInferredFromFilenameOnly() throws {
        let json = "[" + [
            entryJSON("a.SWIFT", "/x/a.SWIFT", "complete", 100, false),
            entryJSON("b.png", "/x/b.png", "complete", 200, false),
            entryJSON("plain", "/x/plain", "complete", 300, false),
            entryJSON(".gitignore", "/x/.gitignore", "complete", 400, false),
            entryJSON("d.foo-bar", "/x/d.foo-bar", "complete", 500, false),
            entryJSON("partial.log", "/x/partial.log", "partial", 2048, false),
            entryJSON("src", "/x/src", "complete", 600, true)
        ].joined(separator: ",") + "]"
        let distribution = try DiskDistribution(entries: decodeEntries(json))

        let byKey = Dictionary(uniqueKeysWithValues: distribution.extensionGroups.map { ($0.extensionHint, $0) })
        #expect(byKey["swift"]?.count == 1)
        #expect(byKey["swift"]?.measuredBytes == 100)
        #expect(byKey["png"]?.count == 1)
        #expect(byKey["无扩展名"]?.count == 3)
        #expect(byKey["无扩展名"]?.measuredBytes == 1200)
        // 组内只有部分测得条目时，占用未能测量，不填 0。
        #expect(byKey["log"]?.count == 1)
        #expect(byKey["log"]?.measuredBytes == nil)
        #expect(distribution.directoryCount == 1)
        #expect(distribution.fileCount == 6)
    }

    @Test func aggregatesSaturateInsteadOfOverflowing() throws {
        let json = "[" + [
            entryJSON("big-a", "/x/big-a", "complete", Int64.max, false),
            entryJSON("big-b", "/x/big-b", "complete", Int64.max, false),
            entryJSON("big-c", "/x/big-c", "complete", Int64.max, false)
        ].joined(separator: ",") + "]"
        let distribution = try DiskDistribution(entries: decodeEntries(json))

        #expect(distribution.measuredBytes == UInt64.max)
        #expect(distribution.sizeBuckets.last?.bytes == UInt64.max)
    }

    @Test func emptyEntriesStayDistinctFromMeasuredZero() throws {
        let distribution = DiskDistribution(entries: [])
        #expect(distribution.observedCount == 0)
        #expect(distribution.measuredBytes == 0)
        #expect(distribution.partialLowerBoundBytes == 0)
        #expect(distribution.sizeBuckets.allSatisfy { $0.count == 0 })
        #expect(distribution.extensionGroups.isEmpty)
        // 空结果未携带任何修改时间。
        #expect(distribution.mtimeCollected == false)
    }

    @Test func bucketLabelsUseBinaryUnitsAndBoundariesAreExclusive() throws {
        let edges: [(Int64, Int)] = [
            (0, 0), (1023, 1), (1024, 2), (10239, 2), (10240, 3), (102399, 3),
            (102400, 4), (1_048_575, 4), (1_048_576, 5), (10_485_759, 5),
            (10_485_760, 6), (104_857_599, 6), (104_857_600, 7)
        ]
        let json = "[" + edges.enumerated().map { i, edge in
            entryJSON("f\(i)", "/x/f\(i)", "complete", edge.0, false)
        }.joined(separator: ",") + "]"
        let distribution = try DiskDistribution(entries: decodeEntries(json))
        let labels = distribution.sizeBuckets.map(\.label)
        #expect(labels == ["0 B", "1 B – 1 KiB", "1 – 10 KiB", "10 – 100 KiB", "100 KiB – 1 MiB", "1 – 10 MiB", "10 – 100 MiB", "≥ 100 MiB"])
        for edge in edges {
            #expect(distribution.sizeBuckets[edge.1].count >= 1, "size \(edge.0) 应落在桶 \(edge.1)")
        }
        // 每个边界值只落入一个桶，互不重叠。
        #expect(distribution.sizeBuckets.reduce(0) { $0 + $1.count } == edges.count)
    }

    @Test func zeroByteCompleteEntryIsMeasuredEmptyNotUnknown() throws {
        let json = "[" + entryJSON("empty", "/x/empty", "complete", 0, true) + "]"
        let distribution = try DiskDistribution(entries: decodeEntries(json))
        #expect(distribution.complete.count == 1)
        #expect(distribution.unknown.isEmpty)
        #expect(distribution.sizeBuckets.first?.count == 1)
        #expect(distribution.sizeBuckets.first?.bytes == 0)
    }

    // MARK: - 修改时间（modified_at）

    @Test func mtimeBucketsSeparateAgeAbnormalUnparseableAndMissing() throws {
        let reference = Date(timeIntervalSince1970: 1_765_000_000)
        let formatter = ISO8601DateFormatter()
        func iso(_ offsetDays: Double) -> String {
            formatter.string(from: reference.addingTimeInterval(offsetDays * 86_400))
        }

        let json = "[" + [
            entryJSON("recent", "/x/recent", "complete", 100, false, mtime: iso(-3)),
            entryJSON("month", "/x/month", "complete", 100, false, mtime: iso(-20)),
            entryJSON("quarter", "/x/quarter", "complete", 100, false, mtime: iso(-60)),
            entryJSON("older", "/x/older", "complete", 100, false, mtime: iso(-120)),
            entryJSON("future", "/x/future", "complete", 100, false, mtime: iso(1)),
            entryJSON("garbled", "/x/garbled", "complete", 100, false, mtime: "not-a-date"),
            entryJSON("no-mtime", "/x/no-mtime", "complete", 100, false),
            entryJSON("partial-with-mtime", "/x/partial-with-mtime", "partial", 2048, false, mtime: iso(-10))
        ].joined(separator: ",") + "]"

        let distribution = try DiskDistribution(entries: decodeEntries(json), referenceDate: reference)

        #expect(distribution.mtimeCollected == true)
        // 桶序：最近7天 / 8–30天 / 31–90天 / >90天 / 异常 / 无法解析 / 未提供
        #expect(distribution.mtimeBuckets.map(\.count) == [1, 1, 1, 1, 1, 1, 2])
        #expect(distribution.mtimeMeasuredCount == 4)
        #expect(distribution.mtimeUnparseableCount == 1)
        #expect(distribution.mtimeMissingCount == 2)

        let byPath = Dictionary(uniqueKeysWithValues: distribution.complete.map { ($0.path, $0) })
        guard case .measured = byPath["/x/recent"]?.mtimeStatus else { return #expect(Bool(false), "recent 应为 measured") }
        guard case .abnormal = byPath["/x/future"]?.mtimeStatus else { return #expect(Bool(false), "future 应为 abnormal") }
        guard case .unparseable = byPath["/x/garbled"]?.mtimeStatus else { return #expect(Bool(false), "garbled 应为 unparseable") }
        guard case .missing = byPath["/x/no-mtime"]?.mtimeStatus else { return #expect(Bool(false), "no-mtime 应为 missing") }

        // partial 即使带了字符串也不纳入修改时间分组，保留部分读取语义。
        #expect(distribution.partial.allSatisfy {
            if case .missing = $0.mtimeStatus { return true }
            return false
        })
    }

    @Test func mtimeCollectedIsFalseWhenNoEntryCarriesAField() throws {
        let json = "[" + entryJSON("plain", "/x/plain", "complete", 100, false) + "]"
        let distribution = try DiskDistribution(entries: decodeEntries(json))
        #expect(distribution.mtimeCollected == false)
        #expect(distribution.mtimeMissingCount == 1)
    }

    @Test func mtimeOfWrongTypeDecodesToNilAndStaysMissing() throws {
        // 与共享解码约定一致：字段错型按 nil，不崩溃、不归类为无法解析。
        let json = """
        [{"name":"weird","path":"/x/weird","scan_status":"complete","size":100,"is_dir":false,"modified_at":12345}]
        """
        let distribution = try DiskDistribution(entries: decodeEntries(json))
        #expect(distribution.complete.first?.modifiedAtRaw == nil)
        guard case .missing = distribution.complete.first?.mtimeStatus else { return #expect(Bool(false)) }
        #expect(distribution.mtimeCollected == false)
    }
}
