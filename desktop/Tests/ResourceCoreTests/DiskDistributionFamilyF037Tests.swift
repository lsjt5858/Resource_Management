import Foundation
import Testing
@testable import ResourceCore

// F037 · 文件族分布独立验证。只解码条目 JSON，不访问宿主目录、不读取日期、
// 不递归子目录。反例覆盖：未知 / 部分 / 边界后缀 / 修改时间不等于最近使用 /
// 族间互斥不双算。

private func decodeEntries(_ json: String) throws -> [DiskReport.Entry] {
    try JSONDecoder().decode([DiskReport.Entry].self, from: Data(json.utf8))
}

private func entryJSON(_ name: String, _ path: String, _ status: String, _ size: Int64, _ isDir: Bool, mtime: String? = nil, lastAccess: String? = nil) -> String {
    var body = "\"name\":\"\(name)\",\"path\":\"\(path)\",\"scan_status\":\"\(status)\",\"size\":\(size),\"is_dir\":\(isDir)"
    if let mtime { body += ",\"modified_at\":\"\(mtime)\"" }
    if let lastAccess { body += ",\"last_access\":\"\(lastAccess)\"" }
    return "{\(body)}"
}

@Suite struct DiskDistributionFamilyF037Tests {

    @Test func eachRequiredFamilyReceivesItsRepresentativeSuffix() throws {
        let json = "[" + [
            entryJSON("model.gguf", "/x/model.gguf", "complete", 100, false),
            entryJSON("lib.dylib", "/x/lib.dylib", "complete", 200, false),
            entryJSON("photo.png", "/x/photo.png", "complete", 300, false),
            entryJSON("bundle.zip", "/x/bundle.zip", "complete", 400, false),
            entryJSON("image.dmg", "/x/image.dmg", "complete", 500, false),
            entryJSON("notes.md", "/x/notes.md", "complete", 600, false)
        ].joined(separator: ",") + "]"
        let distribution = try DiskDistribution(entries: decodeEntries(json))

        let byFamily = Dictionary(uniqueKeysWithValues: distribution.familyGroups.map { ($0.family, $0) })
        #expect(byFamily[.model]?.count == 1)
        #expect(byFamily[.devArtifact]?.count == 1)
        #expect(byFamily[.media]?.count == 1)
        #expect(byFamily[.backup]?.count == 1)
        #expect(byFamily[.image]?.count == 1)
        #expect(byFamily[.other]?.count == 1)

        let byPath = Dictionary(uniqueKeysWithValues: distribution.complete.map { ($0.path, $0) })
        #expect(byPath["/x/model.gguf"]?.family == .model)
        #expect(byPath["/x/lib.dylib"]?.family == .devArtifact)
        #expect(byPath["/x/photo.png"]?.family == .media)
        #expect(byPath["/x/bundle.zip"]?.family == .backup)
        #expect(byPath["/x/image.dmg"]?.family == .image)
        #expect(byPath["/x/notes.md"]?.family == .other)
    }

    @Test func familyCountsAreMutuallyExclusiveAndReconcileWithFileCount() throws {
        let json = "[" + [
            entryJSON("a.gguf", "/x/a.gguf", "complete", 100, false),
            entryJSON("b.gguf", "/x/b.gguf", "partial", 2048, false),
            entryJSON("c.png", "/x/c.png", "unavailable", 0, false),
            entryJSON("d.bin", "/x/d.bin", "weird-status", 0, false),
            entryJSON("dir", "/x/dir", "complete", 4096, true),
            entryJSON("e.zip", "/x/e.zip", "complete", 300, false),
            entryJSON("f.iso", "/x/f.iso", "complete", 400, false)
        ].joined(separator: ",") + "]"
        let distribution = try DiskDistribution(entries: decodeEntries(json))

        // 目录不计入任何文件族；文件数 = 各族计数之和，无重复归属。
        #expect(distribution.directoryCount == 1)
        #expect(distribution.fileCount == 6)
        #expect(distribution.familyGroups.reduce(0) { $0 + $1.count } == distribution.fileCount)

        let all = distribution.complete + distribution.partial + distribution.unavailable + distribution.unknown
        let files = all.filter { !$0.isDirectory }
        let assignedFamilies = files.compactMap { $0.family }
        #expect(assignedFamilies.count == files.count)
        // 每个文件恰好一个族；组间路径集合不相交。
        let paths = distribution.familyGroups.flatMap { group in
            files.filter { $0.family == group.family }.map(\.path)
        }
        #expect(Set(paths).count == paths.count)
    }

    @Test func familyMeasuredBytesCountOnlyCompleteMembers() throws {
        let json = "[" + [
            entryJSON("a.png", "/x/a.png", "complete", 100, false),
            entryJSON("b.png", "/x/b.png", "partial", 5000, false),
            entryJSON("c.zip", "/x/c.zip", "partial", 8000, false),
            entryJSON("d.gguf", "/x/d.gguf", "unavailable", 0, false)
        ].joined(separator: ",") + "]"
        let distribution = try DiskDistribution(entries: decodeEntries(json))

        let byFamily = Dictionary(uniqueKeysWithValues: distribution.familyGroups.map { ($0.family, $0) })
        // 媒体组有完整成员：实测只汇总完整条目，下界不并入。
        #expect(byFamily[.media]?.count == 2)
        #expect(byFamily[.media]?.measuredBytes == 100)
        // 备份组只有部分下界；模型组不可用：占用未能测量，不填 0。
        #expect(byFamily[.backup]?.count == 1)
        #expect(byFamily[.backup]?.measuredBytes == nil)
        #expect(byFamily[.model]?.count == 1)
        #expect(byFamily[.model]?.measuredBytes == nil)
    }

    @Test func suffixBoundariesAreLowercasedAndAmbiguousNamesFallToOther() throws {
        let json = "[" + [
            entryJSON("UPPER.GGUF", "/x/UPPER.GGUF", "complete", 10, false),
            entryJSON(".gitignore", "/x/.gitignore", "complete", 20, false),
            entryJSON("d.foo-bar", "/x/d.foo-bar", "complete", 30, false),
            entryJSON("no-ext", "/x/no-ext", "complete", 40, false),
            entryJSON("gzip.tar.gz", "/x/gzip.tar.gz", "complete", 50, false)
        ].joined(separator: ",") + "]"
        let distribution = try DiskDistribution(entries: decodeEntries(json))

        let byPath = Dictionary(uniqueKeysWithValues: distribution.complete.map { ($0.path, $0) })
        #expect(byPath["/x/UPPER.GGUF"]?.family == .model)
        #expect(byPath["/x/.gitignore"]?.family == .other)
        #expect(byPath["/x/d.foo-bar"]?.family == .other)
        #expect(byPath["/x/no-ext"]?.family == .other)
        // 复合后缀只取末段 gz → 备份；不解析归档内层。
        #expect(byPath["/x/gzip.tar.gz"]?.family == .backup)
    }

    @Test func lastAccessFieldIsNotTreatedAsModificationTime() throws {
        // 生产解码只认 modified_at；last_access 是最近访问时间，不得回填为修改时间。
        let json = "[" + entryJSON(
            "accessed-only", "/x/accessed-only", "complete", 100, false,
            mtime: nil, lastAccess: "2026-12-10T08:00:00Z"
        ) + "]"
        let distribution = try DiskDistribution(entries: decodeEntries(json))

        #expect(distribution.complete.first?.modifiedAtRaw == nil)
        guard case .missing = distribution.complete.first?.mtimeStatus else {
            return #expect(Bool(false), "仅有 last_access 时修改时间应为未提供")
        }
        #expect(distribution.mtimeCollected == false)
    }

    @Test func productionDecoderRejectsUnknownPartialAndNegativeSizeWithoutZeroCoercion() throws {
        let json = "[" + [
            entryJSON("restricted", "/x/restricted", "unavailable", 0, true),
            entryJSON("mystery", "/x/mystery", "weird-status", 0, false),
            entryJSON("negative", "/x/negative", "complete", -1, false),
            entryJSON("partial-empty", "/x/partial-empty", "partial", 0, false),
            entryJSON("known.zip", "/x/known.zip", "complete", 1024, false)
        ].joined(separator: ",") + "]"
        let distribution = try DiskDistribution(entries: decodeEntries(json))

        #expect(distribution.unknown.count == 2)
        #expect(distribution.unavailable.count == 1)
        #expect(distribution.partial.count == 1)
        #expect(distribution.complete.count == 1)
        // 未知 / 不可用 / 缺下界部分条目仍计入族计数，但不计实测字节。
        #expect(distribution.familyGroups.reduce(0) { $0 + $1.count } == 4)
        let byFamily = Dictionary(uniqueKeysWithValues: distribution.familyGroups.map { ($0.family, $0) })
        #expect(byFamily[.backup]?.count == 1)
        #expect(byFamily[.backup]?.measuredBytes == 1024)
        #expect(distribution.measuredBytes == 1024)
        #expect(distribution.partialLowerBoundBytes == 0)
    }

    @Test func realCLISchemaReportDecodesThroughProductionReportModel() throws {
        // 与 analyze --json 输出同构的报告骨架：状态字段、下界、缺字段与末段后缀。
        let reportJSON = """
        {
          "path": "/fixture",
          "scan_status": "complete",
          "total_size": 9408,
          "total_files": 5,
          "entries": [
            {"name": "weights.safetensors", "path": "/fixture/weights.safetensors", "scan_status": "complete", "size": 5120, "is_dir": false, "modified_at": "2026-12-01T10:00:00Z"},
            {"name": "clip.mp4", "path": "/fixture/clip.mp4", "scan_status": "complete", "size": 2048, "is_dir": false, "modified_at": "2026-11-20T10:00:00Z"},
            {"name": "snapshot.dmg", "path": "/fixture/snapshot.dmg", "scan_status": "complete", "size": 1024, "is_dir": false},
            {"name": "archive.tar", "path": "/fixture/archive.tar", "scan_status": "partial", "size": 1024, "is_dir": false},
            {"name": "unknown-dir", "path": "/fixture/unknown-dir", "scan_status": "unavailable", "size": 0, "is_dir": true}
          ],
          "large_files": []
        }
        """
        let report = try JSONDecoder().decode(DiskReport.self, from: Data(reportJSON.utf8))
        let distribution = DiskDistribution(entries: report.entries ?? [])

        let byFamily = Dictionary(uniqueKeysWithValues: distribution.familyGroups.map { ($0.family, $0) })
        #expect(byFamily[.model]?.count == 1)
        #expect(byFamily[.model]?.measuredBytes == 5120)
        #expect(byFamily[.media]?.count == 1)
        #expect(byFamily[.media]?.measuredBytes == 2048)
        #expect(byFamily[.image]?.count == 1)
        #expect(byFamily[.image]?.measuredBytes == 1024)
        #expect(byFamily[.backup]?.count == 1)
        #expect(byFamily[.backup]?.measuredBytes == nil)
        #expect(distribution.directoryCount == 1)
        #expect(distribution.mtimeCollected == true)
    }
}
