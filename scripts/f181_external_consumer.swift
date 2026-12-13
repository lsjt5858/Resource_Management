import Foundation
// F181 · 非 @testable 的独立外部消费方样例（普通 `import ResourceCore`）。
//
// 本文件由 scripts/verify-f179-f181-scoped.py 编译并链接到 ResourceCore，
// 显式标注 DirectoryGrowth / ChildChange / Result 类型，调用 compare 与
// DirectoryComparisonSession.accept，断言比较结果。不启动应用、不读宿主目录。
//
// 这不是 SwiftPM 测试目标：外部合同以跨模块普通导入为准，避免依赖 @testable
// 暴露的内部符号。若公开合同日后收窄，本样例应在编译期先行报错。

import ResourceCore

enum F181ProbeError: Error { case mismatch(String) }

func f181MakeReport(path: String, total: Int64, status: String, entries: [[String: Any]]?) throws -> DiskReport {
    var fields: [String: Any] = [
        "path": path, "total_size": total, "scan_status": status, "overview": false
    ]
    fields["entries"] = entries
    let data = try JSONSerialization.data(withJSONObject: fields)
    return try JSONDecoder().decode(DiskReport.self, from: data)
}

func f181DirEntry(_ name: String, _ path: String, _ size: Int64) -> [String: Any] {
    ["name": name, "path": path, "scan_status": "complete", "size": size, "is_dir": true]
}

@main struct ExternalConsumerF181 {
    static func main() throws {
        // 1) 总量比较：五种状态与 Equatable 结果显式标注。
        let sameA = try f181MakeReport(path: "/p", total: 1000, status: "complete", entries: nil)
        let sameB = try f181MakeReport(path: "/p", total: 1000, status: "complete", entries: nil)
        let grown = try f181MakeReport(path: "/p", total: 2500, status: "complete", entries: nil)
        let shrunk = try f181MakeReport(path: "/p", total: 1000, status: "complete", entries: nil)
        let partial = try f181MakeReport(path: "/p", total: 4000, status: "partial", entries: nil)
        let other = try f181MakeReport(path: "/q", total: 1000, status: "complete", entries: nil)

        let unchanged: DirectoryGrowth = DirectoryGrowth.compare(earlier: sameA, later: sameB)
        let increased: DirectoryGrowth = DirectoryGrowth.compare(earlier: sameA, later: grown)
        let decreased: DirectoryGrowth = DirectoryGrowth.compare(earlier: grown, later: shrunk)
        let unverified: DirectoryGrowth = DirectoryGrowth.compare(earlier: sameA, later: partial)
        let scope: DirectoryGrowth = DirectoryGrowth.compare(earlier: sameA, later: other)

        guard unchanged == .unchanged else { throw F181ProbeError.mismatch("unchanged") }
        guard increased == .increased(bytes: 1500) else { throw F181ProbeError.mismatch("increased") }
        guard decreased == .decreased(bytes: 1500) else { throw F181ProbeError.mismatch("decreased") }
        guard unverified == .unverified else { throw F181ProbeError.mismatch("unverified") }
        guard scope == .differentScope else { throw F181ProbeError.mismatch("differentScope") }

        // 2) 会话公开结果：Result.total 与 childIncreases 显式类型可达。
        let priorEntries = [f181DirEntry("a", "/p/a", 100), f181DirEntry("b", "/p/b", 200)]
        let laterEntries = [f181DirEntry("a", "/p/a", 300), f181DirEntry("b", "/p/b", 200)]
        let prior = try f181MakeReport(path: "/p", total: 300, status: "complete", entries: priorEntries)
        let after = try f181MakeReport(path: "/p", total: 500, status: "complete", entries: laterEntries)

        var session = DirectoryComparisonSession()
        session.accept(prior, forSelectedPath: "/p", childLimit: 5)
        session.accept(after, forSelectedPath: "/p", childLimit: 5)
        guard let result: DirectoryComparisonSession.Result = session.result else {
            throw F181ProbeError.mismatch("session result missing")
        }
        guard result.total == .increased(bytes: 200) else { throw F181ProbeError.mismatch("session total") }
        let detail: DirectoryGrowth.ChildComparison? = result.childComparison
        guard let detail, detail.comparableDirectories == 2, detail.increasingDirectories == 1,
              detail.largestIncreases == result.childIncreases else { throw F181ProbeError.mismatch("public ChildComparison") }
        let increases: [DirectoryGrowth.ChildChange]? = result.childIncreases
        guard let increases, increases.map(\.bytes) == [200] else {
            throw F181ProbeError.mismatch("child increases: \(String(describing: increases))")
        }
        guard increases.first?.path == "/p/a" else { throw F181ProbeError.mismatch("child path") }

        print("PASS F181: public compare states, session Result, ChildComparison and ChildChange reachable externally")
    }
}
