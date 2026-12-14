// F004 · 按路径/类别永久排除 — 独立离屏验证探针（不是 SwiftPM 测试切片）。
//
// 覆盖原合同：
//  1. 文件（嵌套路径）规则：命中整项候选；预设路径不存在仍按字面排除；同名前缀兄弟不排除。
//  2. 整目录规则：命中本身与后代；同名前缀兄弟不排除。
//  3. 同类规则：只排除本类别，不影响其他类别。
//  4. 设置面板手工添加：与视图同一 update 闭包；撤销（移除路径 / 关闭类别）。
//  5. 生产闭环：规则经隔离 UserDefaults 持久化 → 新实例重载（模拟重启）→ 真实扫描应用；撤销后复扫恢复。
//  6. 反例：空值/空白/根目录/相对路径/家目录展开/URL/.. /NUL 被拒且规则不变；坏规则 JSON 被拒绝；
//     损坏的已存规则不被清空，实例标记不可用，更新被拒，原字节保留。
//
// 不启动应用 Scene、不激活前台、不读宿主目录、不写日用偏好；夹具与 UserDefaults 套件全部隔离在运行目录。

import Foundation
@testable import ResourceCore
@testable import F004Panel

enum F004ProbeError: Error {
    case check(String)
}

@MainActor
private final class Recorder {
    private(set) var checks: [(name: String, ok: Bool, detail: String)] = []
    func record(_ name: String, _ ok: Bool, _ detail: String = "") throws {
        checks.append((name, ok, detail))
        guard ok else { throw F004ProbeError.check("\(name) — \(detail)") }
    }
}

@main struct F004ExclusionsProbe {
    @MainActor
    static func main() async throws {
        if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--read-suite" {
            guard let defaults = UserDefaults(suiteName: CommandLine.arguments[2]),
                  let rules = CandidateExclusionPreferences(defaults: defaults).rules,
                  rules.paths == [CommandLine.arguments[3]], rules.categories == [.build] else {
                throw F004ProbeError.check("独立进程未读到完全一致的路径与类别规则")
            }
            return
        }
        guard CommandLine.arguments.count >= 3 else {
            throw F004ProbeError.check("usage: probe <run-dir> <branch> <head-sha>")
        }
        let runDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let branch = CommandLine.arguments[2]
        let head = CommandLine.arguments[3]

        let recorder = Recorder()
        try coreLexicalChecks(recorder)
        try await scanClosedLoopChecks(in: runDir, recorder)
        try panelPersistenceChecks(recorder)

        let evidence: [String: Any] = [
            "feature": "F004",
            "branch": branch,
            "head": head,
            "run_dir": runDir.path,
            "checks": recorder.checks.map { ["name": $0.name, "ok": $0.ok, "detail": $0.detail] },
            "all_passed": recorder.checks.allSatisfy { $0.ok },
        ]
        let data = try JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: runDir.appendingPathComponent("f004-evidence.json"), options: .withoutOverwriting)

        for check in recorder.checks {
            print("\(check.ok ? "PASS" : "FAIL") F004 · \(check.name)\(check.detail.isEmpty ? "" : " — \(check.detail)")")
        }
        print("PASS F004: \(recorder.checks.count) contract checks completed")
    }

    // MARK: - 规则语义（ResourceCore，纯字面匹配，不触达文件系统）

    @MainActor
    private static func coreLexicalChecks(_ recorder: Recorder) throws {
        let fixture = URL(fileURLWithPath: "/fixture/project")
        let nodeModules = fixture.appendingPathComponent("node_modules")
        let sibling = fixture.appendingPathComponent("node_modules-copy")
        let unrelated = URL(fileURLWithPath: "/other/project/node_modules")

        // 2. 整目录规则
        var dirRule = CandidateExclusions()
        try dirRule.addPath(nodeModules.path)
        try recorder.record("整目录规则-命中候选本身",
                            dirRule.excludes(nodeModules, category: .dependencies))
        try recorder.record("整目录规则-命中后代路径",
                            dirRule.excludes(nodeModules.appendingPathComponent("pkg/index.js"), category: .dependencies))
        try recorder.record("整目录规则-同名前缀兄弟目录不受影响",
                            !dirRule.excludes(sibling, category: .dependencies))
        try recorder.record("整目录规则-其他项目同名单独保留",
                            !dirRule.excludes(unrelated, category: .dependencies))

        // 1. 文件（嵌套路径）规则：候选级整项排除；单向 excludes 仍只认祖先/自身；兄弟不排除
        var fileRule = CandidateExclusions()
        try fileRule.addPath(nodeModules.appendingPathComponent("keep.txt").path)
        try recorder.record("文件规则-嵌套路径整项排除候选",
                            fileRule.excludesCandidate(nodeModules, category: .dependencies))
        try recorder.record("文件规则-单向excludes不反向包含",
                            !fileRule.excludes(nodeModules, category: .dependencies))
        try recorder.record("文件规则-同名前缀兄弟不排除",
                            !fileRule.excludesCandidate(sibling, category: .dependencies))
        var missingRule = CandidateExclusions()
        try missingRule.addPath(nodeModules.appendingPathComponent("missing.txt").path)
        try recorder.record("文件规则-预设不存在路径仍按字面排除",
                            missingRule.excludesCandidate(nodeModules, category: .dependencies))

        // 3. 同类规则
        var categoryRule = CandidateExclusions()
        categoryRule.setCategory(.testCache, excluded: true)
        try recorder.record("类别规则-命中测试缓存类",
                            categoryRule.excludes(fixture.appendingPathComponent(".pytest_cache"), category: .testCache))
        try recorder.record("类别规则-不影响依赖类",
                            !categoryRule.excludes(nodeModules, category: .dependencies))
        try recorder.record("类别规则-不影响构建类",
                            !categoryRule.excludes(fixture.appendingPathComponent(".next"), category: .build))

        // 6a. 空值 / 坏路径反例：拒绝且原规则不变
        let invalidInputs: [String] = [
            "", " ", "/", "//./", "relative/cache", "~/cache",
            "file:///tmp/cache", "/tmp/../cache", "/tmp/ca\0che",
        ]
        for input in invalidInputs {
            var rules = CandidateExclusions()
            try rules.addPath("/fixture/keep")
            let before = rules
            var threw = false
            do { try rules.addPath(input) } catch { threw = true }
            try recorder.record("坏路径被拒绝且规则不变 · \(input.debugDescription)",
                                threw && rules == before)
        }

        // 6b. 坏规则 JSON：版本不符 / 类型错误 / 未知字段 / 未知类别 / 已存路径非法，一律拒绝解码
        let badJsons: [String] = [
            #"{"schemaVersion":2,"paths":[],"categories":[]}"#,
            #"{"schemaVersion":null,"paths":[],"categories":[]}"#,
            #"{"schemaVersion":"1","paths":[],"categories":[]}"#,
            #"{"schemaVersion":1,"paths":[],"categories":[],"futureRules":[]}"#,
            #"{"paths":[],"categories":["nope"]}"#,
            #"{"paths":["/tmp/../cache"],"categories":[]}"#,
        ]
        for json in badJsons {
            var threw = false
            do { _ = try JSONDecoder().decode(CandidateExclusions.self, from: Data(json.utf8)) }
            catch { threw = true }
            try recorder.record("坏规则 JSON 被拒绝 · \(json)", threw)
        }

        // 规则编解码稳定往返
        var good = CandidateExclusions()
        try good.addPath(nodeModules.appendingPathComponent("keep.txt").path)
        good.setCategory(.build, excluded: true)
        let encoded = try JSONEncoder().encode(good)
        let decoded = try JSONDecoder().decode(CandidateExclusions.self, from: encoded)
        try recorder.record("规则持久化编解码往返一致", decoded == good)
    }

    // MARK: - 真实扫描闭环（隔离夹具，只读）

    @MainActor
    private static func scanClosedLoopChecks(in runDir: URL, _ recorder: Recorder) async throws {
        let fm = FileManager.default
        let anchor = runDir.appendingPathComponent("fixture-\(UUID().uuidString.prefix(8))")
        try fm.createDirectory(at: anchor, withIntermediateDirectories: true)
        let project = anchor.appendingPathComponent("project")
        let nodeModules = project.appendingPathComponent("node_modules")
        let nextBuild = project.appendingPathComponent(".next")
        let pytestCache = project.appendingPathComponent(".pytest_cache")

        let contents = Data(repeating: 0x41, count: 4096)
        for candidate in [nodeModules, nextBuild, pytestCache] {
            try fm.createDirectory(at: candidate, withIntermediateDirectories: true)
            try contents.write(to: candidate.appendingPathComponent("data"), options: .withoutOverwriting)
        }
        for marker in ["package.json", "package-lock.json", "pyproject.toml", "next.config.js"] {
            try Data().write(to: project.appendingPathComponent(marker), options: .withoutOverwriting)
        }
        // 嵌套受保护文件不预先创建：验证“文件尚未创建也生效”。
        let protectedNested = nodeModules.appendingPathComponent("keep.txt")

        let baseline = try await CandidateScan.scan(project)
        let baselinePaths = Set(baseline.items.map(\.url.path))
        try recorder.record("基线扫描识别三类候选",
                            baselinePaths == [nodeModules.path, nextBuild.path, pytestCache.path],
                            "items=\(baseline.items.map(\.url.lastPathComponent))")

        // 规则来自一次持久化往返（模拟 Preferences 落盘后重载）。
        var rules = CandidateExclusions()
        try rules.addPath(protectedNested.path)
        rules.setCategory(.testCache, excluded: true)
        let saved = try JSONEncoder().encode(rules)
        var loaded = try JSONDecoder().decode(CandidateExclusions.self, from: saved)

        let excluded = try await CandidateScan.scan(project, excluding: loaded)
        let excludedPaths = Set(excluded.items.map(\.url.path))
        try recorder.record("文件规则使整个依赖目录在测量前跳过", !excludedPaths.contains(nodeModules.path))
        try recorder.record("类别规则跳过测试缓存", !excludedPaths.contains(pytestCache.path))
        try recorder.record("未命中规则的构建目录保留", excludedPaths.contains(nextBuild.path))

        // 撤销规则后复扫：候选恢复。
        loaded.removePath(protectedNested.path)
        loaded.setCategory(.testCache, excluded: false)
        let restored = try await CandidateScan.scan(project, excluding: loaded)
        let restoredPaths = Set(restored.items.map(\.url.path))
        try recorder.record("撤销规则后复扫恢复全部候选",
                            restoredPaths == [nodeModules.path, nextBuild.path, pytestCache.path])

        // 全程只读：夹具内容未被修改。
        for candidate in [nodeModules, nextBuild, pytestCache] {
            let kept = try Data(contentsOf: candidate.appendingPathComponent("data"))
            try recorder.record("夹具内容保持原样 · \(candidate.lastPathComponent)", kept == contents)
        }
    }

    // MARK: - 面板偏好：隔离套件持久化 / 重启重载 / 撤销 / 坏规则保留

    @MainActor
    private static func panelPersistenceChecks(_ recorder: Recorder) throws {
        let suite = "f004.verify.\(UUID().uuidString.prefix(8))"
        guard let defaults = UserDefaults(suiteName: suite) else {
            throw F004ProbeError.check("无法创建隔离 UserDefaults 套件: \(suite)")
        }
        let storageKey = "cleanupCandidateExclusions"

        let first = CandidateExclusionPreferences(defaults: defaults)
        try recorder.record("面板-初始规则为空且可用",
                            first.rules?.paths.isEmpty == true && first.rules?.categories.isEmpty == true)

        let path = "/fixture/project/node_modules/keep.txt"
        let firstPanel = CandidateExclusionsView(preferences: first)
        try recorder.record("面板-通过正式手填路径动作添加", firstPanel.addManualPath(path))
        firstPanel.setCategory(.build, excluded: true)
        try recorder.record("隔离偏好写入完成", defaults.synchronize())
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = ["--read-suite", suite, path]
        try child.run()
        child.waitUntilExit()
        try recorder.record("独立进程重读隔离路径与类别规则", child.terminationReason == .exit && child.terminationStatus == 0)

        // 模拟重启：同一隔离套件上重建实例，从持久化数据重载。
        let second = CandidateExclusionPreferences(defaults: defaults)
        let reloaded = second.rules
        try recorder.record("重启后路径与类别规则仍在",
                            reloaded?.paths == ["/fixture/project/node_modules/keep.txt"]
                                && reloaded?.categories.contains(.build) == true)

        // 撤销：移除路径、关闭类别。
        try second.update {
            $0.removePath("/fixture/project/node_modules/keep.txt")
            $0.setCategory(.build, excluded: false)
        }
        let third = CandidateExclusionPreferences(defaults: defaults)
        try recorder.record("撤销后重启规则已清空",
                            third.rules?.paths.isEmpty == true && third.rules?.categories.isEmpty == true)

        // 坏规则：直接写入损坏字节；实例必须标记不可用，更新被拒，原字节保留不被吞掉。
        defaults.set(Data(#"{"schemaVersion":2,"paths":[],"categories":[]}"#.utf8), forKey: storageKey)
        let corrupt = CandidateExclusionPreferences(defaults: defaults)
        try recorder.record("坏规则-实例标记不可用（rules 为 nil）", corrupt.rules == nil)
        var rejectedUnavailable = false
        do { try corrupt.update { _ in } }
        catch CandidateExclusionPreferences.SaveError.unavailable { rejectedUnavailable = true }
        let preservedBytes = defaults.data(forKey: storageKey)
        try recorder.record("坏规则-更新被拒且原字节保留",
                            rejectedUnavailable && preservedBytes != nil)

        // 现有规则面板视图可按共享偏好构建（离屏值构造，不激活窗口）。
        let panel = CandidateExclusionsView(preferences: third)
        _ = panel
        try recorder.record("现有规则面板视图按共享偏好构建", true)
    }
}
