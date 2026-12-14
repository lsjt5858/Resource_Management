import Foundation
import ResourceCore

enum VerifyError: Error { case assertion(String) }

func check(_ cond: Bool, _ msg: String) throws {
    if !cond { throw VerifyError.assertion(msg) }
}

func run(_ jsonPath: String) throws {
    let data = try Data(contentsOf: URL(fileURLWithPath: jsonPath))
    let report = try JSONDecoder().decode(DiskReport.self, from: data)
    let dist = DiskDistribution(entries: report.entries ?? [])
    let all = dist.complete + dist.partial + dist.unavailable + dist.unknown
    let files = all.filter { !$0.isDirectory }

    print("--- \(jsonPath)")
    print("scan_status=\(report.scan_status) entries=\(report.entries?.count ?? 0) files=\(dist.fileCount) dirs=\(dist.directoryCount) observed=\(dist.observedCount)")
    for g in dist.familyGroups {
        print("FAMILY \(g.family.rawValue) \(g.family.label) count=\(g.count) bytes=\(g.measuredBytes.map { String($0) } ?? "nil")")
    }
    print("complete=\(dist.complete.count) partial=\(dist.partial.count) unavailable=\(dist.unavailable.count) unknown=\(dist.unknown.count)")
    print("measuredBytes=\(dist.measuredBytes) partialLowerBound=\(dist.partialLowerBoundBytes)")
    print("mtimeCollected=\(dist.mtimeCollected) mtimeMeasured=\(dist.mtimeMeasuredCount) missing=\(dist.mtimeMissingCount) unparseable=\(dist.mtimeUnparseableCount)")

    // 互斥：文件族计数之和 = 文件数；每条路径只入一族；目录不入族。
    try check(dist.familyGroups.reduce(0) { $0 + $1.count } == files.count, "family count != file count")
    let paths = dist.familyGroups.flatMap { group in
        files.filter { $0.family == group.family }.map(\.path)
    }
    try check(Set(paths).count == paths.count, "family path double counted")
    try check(files.allSatisfy { $0.family != nil }, "file missing family")
    try check(all.filter(\.isDirectory).allSatisfy { $0.family == nil }, "directory assigned a family")
    // 非完整条目不携带实测修改时间；modified_at 不等于最近使用。
    try check((dist.partial + dist.unavailable + dist.unknown).allSatisfy {
        if case .missing = $0.mtimeStatus { return true }
        return false
    }, "non-complete entry carries measured mtime")
    print("PASS invariants: mutual exclusion, directory exclusion, mtime status parity")
}

let paths = CommandLine.arguments.dropFirst()
for path in paths {
    try run(path)
}
print("PASS F037 production decode + family grouping")
