import Foundation
import Testing
@testable import ResourceCore

// F035 · 占用面积图纯模型。独立 fixtures：只解码条目 JSON，不访问宿主目录、
// 不递归子目录、不读取宿主索引。

private func decodeEntries(_ json: String) throws -> [DiskReport.Entry] {
    try JSONDecoder().decode([DiskReport.Entry].self, from: Data(json.utf8))
}

private func entryJSON(_ name: String, _ path: String, _ status: String, _ size: Int64, _ isDir: Bool) -> String {
    """
    {"name":"\(name)","path":"\(path)","scan_status":"\(status)","size":\(size),"is_dir":\(isDir)}
    """
}

@Suite struct DiskTreemapTests {

    @Test func onlyMeasuredPositiveEntriesJoinTheArea() throws {
        let json = "[" + [
            entryJSON("big.bin", "/x/big.bin", "complete", 3072, false),
            entryJSON("empty", "/x/empty", "complete", 0, true),
            entryJSON("partial.log", "/x/partial.log", "partial", 1024, false),
            entryJSON("restricted", "/x/restricted", "unavailable", 0, true),
            entryJSON("weird", "/x/weird", "weird-status", 0, false),
            entryJSON("negative", "/x/negative", "complete", -1, false)
        ].joined(separator: ",") + "]"
        let tree = try DiskTreemap(entries: decodeEntries(json))

        #expect(tree.measuredBytes == 3072)
        #expect(tree.tiles.count == 1)
        #expect(tree.tiles[0].path == "/x/big.bin")
        #expect(tree.excluded.zeroMeasured == 1)
        #expect(tree.excluded.partial == 1)
        #expect(tree.excluded.partialLowerBoundBytes == 1024)
        #expect(tree.excluded.unavailable == 1)
        #expect(tree.excluded.unknown == 2)
        #expect(tree.hasMeasuredArea)
    }

    @Test func tileAreasFollowByteProportionsAndStayInsideUnitRect() throws {
        let json = "[" + [
            entryJSON("large", "/x/large", "complete", 3072, false),
            entryJSON("small", "/x/small", "complete", 1024, false)
        ].joined(separator: ",") + "]"
        let tree = try DiskTreemap(entries: decodeEntries(json))

        #expect(tree.tiles.count == 2)
        let byPath = Dictionary(uniqueKeysWithValues: tree.tiles.map { ($0.path, $0) })
        let large = try #require(byPath["/x/large"])
        let small = try #require(byPath["/x/small"])

        #expect(abs(large.fraction - 0.75) < 0.001)
        #expect(abs(small.fraction - 0.25) < 0.001)
        #expect(abs(large.rect.width * large.rect.height - 0.75) < 0.02)
        #expect(abs(small.rect.width * small.rect.height - 0.25) < 0.02)

        for tile in tree.tiles {
            let r = tile.rect
            #expect(r.x >= -0.001 && r.y >= -0.001)
            #expect(r.x + r.width <= 1.001 && r.y + r.height <= 1.001)
            #expect(r.width >= 0 && r.height >= 0)
        }
        let fractionSum = tree.tiles.reduce(0.0) { $0 + $1.fraction }
        #expect(abs(fractionSum - 1.0) < 0.001)
    }

    @Test func layoutIsDeterministicAcrossRebuilds() throws {
        let json = "[" + [
            entryJSON("a", "/x/a", "complete", 5000, false),
            entryJSON("b", "/x/b", "complete", 3000, false),
            entryJSON("c", "/x/c", "complete", 1000, false),
            entryJSON("d", "/x/d", "complete", 500, false)
        ].joined(separator: ",") + "]"
        let entries = try decodeEntries(json)
        let first = DiskTreemap(entries: entries)
        let second = DiskTreemap(entries: entries)

        #expect(first.tiles.map(\.path) == second.tiles.map(\.path))
        #expect(first.tiles.map(\.rect) == second.tiles.map(\.rect))
        // 字节降序、同字节路径升序。
        #expect(first.tiles.map(\.bytes) == [5000, 3000, 1000, 500])
    }

    @Test func hugeSizesSaturateButFractionsStayProportional() throws {
        let json = "[" + [
            entryJSON("big-a", "/x/big-a", "complete", Int64.max, false),
            entryJSON("big-b", "/x/big-b", "complete", Int64.max, false),
            entryJSON("big-c", "/x/big-c", "complete", Int64.max, false)
        ].joined(separator: ",") + "]"
        let tree = try DiskTreemap(entries: decodeEntries(json))

        // 合计在 UInt64 上饱和，界面不得展示成精确字节。
        #expect(tree.measuredBytes == .max)
        #expect(tree.measuredBytesSaturated == true)
        #expect(tree.tiles.count == 3)

        // 比例走未饱和 Double 权重：三者均等，比例和仍为 1，不会因饱和 >1。
        let fractionSum = tree.tiles.reduce(0.0) { $0 + $1.fraction }
        #expect(abs(fractionSum - 1.0) < 0.001)
        #expect(tree.tiles.allSatisfy { abs($0.fraction - 1.0 / 3.0) < 0.001 })
    }

    @Test func manyEntriesAreAggregatedIntoOneRemainderTile() throws {
        var rows: [String] = []
        for i in 0..<10 {
            rows.append(entryJSON("f\(i)", "/x/f\(i)", "complete", Int64(1000 - i * 100), false))
        }
        let tree = try DiskTreemap(entries: decodeEntries("[" + rows.joined(separator: ",") + "]"),
                                   tileLimit: 3)

        #expect(tree.tiles.count == 4)
        #expect(tree.hiddenCount == 7)
        #expect(tree.hiddenBytes == UInt64(700) + UInt64(600) + UInt64(500) + UInt64(400) + UInt64(300) + UInt64(200) + UInt64(100))
        let aggregate = try #require(tree.tiles.first { $0.isAggregate })
        #expect(aggregate.name.hasPrefix("其余 7 项"))
        #expect(aggregate.bytes == tree.hiddenBytes)
        // 余量瓦片按比例保留面积，不把尾部条目丢弃。
        #expect(aggregate.fraction > 0)
        let visiblePaths = tree.tiles.filter { !$0.isAggregate }.map(\.path)
        #expect(visiblePaths == ["/x/f0", "/x/f1", "/x/f2"])
    }

    @Test func hiddenMembersRetainAggregatedEntriesInMeasuredOrder() throws {
        var rows: [String] = []
        for i in 0..<10 {
            rows.append(entryJSON("f\(i)", "/x/f\(i)", "complete", Int64(1000 - i * 100), false))
        }
        let tree = try DiskTreemap(entries: decodeEntries("[" + rows.joined(separator: ",") + "]"),
                                   tileLimit: 3)

        #expect(tree.hiddenMembers.count == 7)
        #expect(tree.hiddenMembers.map(\.path) == ["/x/f3", "/x/f4", "/x/f5", "/x/f6", "/x/f7", "/x/f8", "/x/f9"])
        #expect(tree.hiddenMembers.map(\.bytes) == [700, 600, 500, 400, 300, 200, 100].map(UInt64.init))
        #expect(tree.hiddenMembers.allSatisfy { !$0.isDirectory })
        #expect(tree.hiddenMembers.map(\.name) == (3...9).map { "f\($0)" })
        // 未超限时成员明细为空。
        let small = try DiskTreemap(entries: decodeEntries("[" + [
            entryJSON("a", "/x/a", "complete", 500, true)
        ].joined(separator: ",") + "]"))
        #expect(small.hiddenMembers.isEmpty)
    }

    @Test func aggregateTileMarksOverflowInsteadOfShowingSaturatedBytes() throws {        var rows: [String] = []
        for i in 0..<10 {
            rows.append(entryJSON("f\(i)", "/x/f\(i)", "complete", Int64.max, false))
        }
        let tree = try DiskTreemap(entries: decodeEntries("[" + rows.joined(separator: ",") + "]"),
                                   tileLimit: 3)

        let aggregate = try #require(tree.tiles.first { $0.isAggregate })
        #expect(aggregate.bytes == .max)
        #expect(aggregate.bytesSaturated == true)
        #expect(tree.tiles.filter { !$0.isAggregate }.allSatisfy { !$0.bytesSaturated })
        // 比例仍按未饱和权重，和为 1。
        let fractionSum = tree.tiles.reduce(0.0) { $0 + $1.fraction }
        #expect(abs(fractionSum - 1.0) < 0.001)
    }

    @Test func emptyAndAllExcludedInputsRenderNoArea() throws {
        let empty = DiskTreemap(entries: [])
        #expect(empty.tiles.isEmpty)
        #expect(empty.measuredBytes == 0)
        #expect(!empty.hasMeasuredArea)

        let json = "[" + [
            entryJSON("partial.log", "/x/partial.log", "partial", 0, false),
            entryJSON("restricted", "/x/restricted", "unavailable", 0, true)
        ].joined(separator: ",") + "]"
        let allExcluded = try DiskTreemap(entries: decodeEntries(json))
        #expect(allExcluded.tiles.isEmpty)
        #expect(allExcluded.measuredBytes == 0)
        #expect(allExcluded.excluded.partial == 1)
        #expect(allExcluded.excluded.unavailable == 1)
        #expect(allExcluded.excluded.partialLowerBoundBytes == 0)
    }
}
