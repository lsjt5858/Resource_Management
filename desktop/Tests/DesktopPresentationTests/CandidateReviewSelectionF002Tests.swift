import Foundation
import Testing
@testable import ResourceCore
@testable import ResourceManagement

// F002 · 推荐、全选与取消选择（候选审查页控制链路）
//
// Contract under test (功能全览 F002 b：按类别、单项调整勾选，恢复推荐；
// “全选”与“只选安全项”并不等价；不可选项永不可导出):
// 1. A real scan of an isolated project feeds the production review session;
//    the preset/single-item controls reach the same production selection state
//    the candidate page binds to, and every readback agrees: `selected`,
//    `selectedItems`, estimated bytes and the Markdown path set.
// 2. Counter-examples:
//    - 全选（所有可审查项）≠ 只选推荐（安全）项：人工确认项只进全选，不进推荐集。
//    - 不可选（受保护 / 测量不全 / 触发保留条件）项既不能被勾选，也永不进入清单导出。
//    - 类别预设只收该类别下的可审查项；未知 id 与单项关闭都是静默无操作。
//    - 恢复推荐后只保留推荐集，手动加入的人工确认项不会被保留。
// 3. A fresh snapshot (or a session reset) starts from an empty selection;
//    excluded candidates stay out of selection and export. The chain only
//    reads the isolated fixture — no cleanup, no preference write, no real
//    pasteboard is touched here.

@MainActor
@Suite struct CandidateReviewSelectionF002Tests {

    // MARK: - 实际扫描 → 生产会话 → 状态读回

    @Test func realScanFeedsSessionAndPresetReadbacksAgree() async throws {
        let project = try makeIsolatedProject()
        let report = try await CandidateScan.scan(project)
        let session = CandidateReviewSession(report: report, exclusions: CandidateExclusions())

        #expect(report.items.contains { $0.category == .testCache })
        #expect(session.review.selected.isEmpty)
        #expect(session.review.selectedItems.isEmpty)
        #expect(session.review.selectedEstimatedBytes == 0)
        #expect(session.review.markdownForSelectedItems() == nil)

        // 推荐：走页面控制入口，只恢复本次完整扫描中的推荐（测试/检查缓存）项。
        session.applyRecommended()
        let recommendedIds = Set(session.review.visibleItems.filter { session.review.risk(for: $0) == .recommended }.map { $0.id })
        #expect(session.review.selected == recommendedIds)
        try expectReadbackAgrees(session.review)

        // 全选：所有可审查项；读回集合与清单一致。
        session.selectAllReviewable()
        let reviewableIds = Set(session.review.visibleItems.filter { session.review.risk(for: $0) != .protected }.map { $0.id })
        #expect(session.review.selected == reviewableIds)
        try expectReadbackAgrees(session.review)

        // 取消选择：清空预设，清单与估算同时归零。
        session.clearSelection()
        #expect(session.review.selected.isEmpty)
        #expect(session.review.selectedItems.isEmpty)
        #expect(session.review.selectedEstimatedBytes == 0)
        #expect(session.review.markdownForSelectedItems() == nil)
    }

    // MARK: - 反例：全选 ≠ 只选安全（推荐）项

    @Test func allSelectionIsNotEquivalentToRecommendedSafeSet() throws {
        let cache = fixture("app-cache", .testCache, bytes: 4096)
        let dependencies = fixture("node_modules", .dependencies, bytes: 8192)
        let build = fixture(".next", .build, bytes: 16_384)
        let reviewable = [cache, dependencies, build]
        var review = CandidateReview(
            report: .init(items: reviewable, complete: true), exclusions: CandidateExclusions())

        review.apply(.all)
        let allIds = Set(review.selectedItems.map { $0.id })
        #expect(allIds == Set(reviewable.map { $0.id }))
        // 人工确认项只进全选，不进推荐集。
        #expect(allIds.contains(dependencies.id) && allIds.contains(build.id))

        review.apply(.recommended)
        let recommendedIds = Set(review.selectedItems.map { $0.id })
        #expect(recommendedIds == [cache.id])
        #expect(recommendedIds != allIds)
        #expect(recommendedIds.isSubset(of: allIds))
        #expect(!recommendedIds.contains(dependencies.id) && !recommendedIds.contains(build.id))
        try expectReadbackAgrees(review)
    }

    // MARK: - 反例：不可选项永不可选、永不可导出

    @Test func protectedItemsNeverEnterSelectionOrExport() throws {
        let reviewable = fixture("cache", .testCache, bytes: 4096)
        let protectedItem = fixture("partial-cache", .testCache, bytes: 8192,
                                     limitations: [.unreadable])
        var review = CandidateReview(
            report: .init(items: [reviewable, protectedItem], complete: false),
            exclusions: CandidateExclusions())

        #expect(review.risk(for: protectedItem) == .protected)

        // 预设全选也不会收进受保护项。
        review.apply(.all)
        #expect(review.selectedItems.map { $0.id } == [reviewable.id])
        #expect(!review.selected.contains(protectedItem.id))

        // 单项强行勾选是静默无操作。
        review.set(protectedItem.id, selected: true)
        #expect(!review.selected.contains(protectedItem.id))
        review.set("/unrecognized-id", selected: true)
        #expect(review.selectedItems.map { $0.id } == [reviewable.id])

        let markdown = try #require(review.markdownForSelectedItems())
        #expect(!markdown.contains(protectedItem.id))
        #expect(!markdown.contains(protectedItem.reason))
        #expect(protectedItem.matchedMarkers.allSatisfy { !markdown.contains($0) })
        #expect(review.selectedEstimatedBytes == reviewable.measuredBytes)
    }

    // MARK: - 单项勾选 / 取消 / 未知 id 无操作

    @Test func singleItemToggleAndUnknownIdAreNoOps() throws {
        let first = fixture("cache-a", .testCache)
        let second = fixture("cache-b", .testCache)
        var review = CandidateReview(
            report: .init(items: [first, second], complete: true), exclusions: CandidateExclusions())

        review.set(first.id, selected: true)
        #expect(review.selected == [first.id])
        try expectReadbackAgrees(review)

        review.set(first.id, selected: false)
        #expect(review.selected.isEmpty)

        review.set("does-not-exist", selected: true)
        #expect(review.selected.isEmpty)
    }

    // MARK: - 类别预设：只收该类别下的可审查项（含同类受保护项剔除）

    @Test func categoryPresetSelectsOnlyReviewableOfThatCategory() throws {
        let deps = fixture("node_modules", .dependencies, bytes: 8192)
        let protectedDeps = fixture("node_modules-partial", .dependencies, bytes: 4096,
                                     limitations: [.budget])
        let build = fixture(".next", .build, bytes: 16_384)
        let cache = fixture(".ruff_cache", .testCache, bytes: 2048)
        var review = CandidateReview(
            report: .init(items: [deps, protectedDeps, build, cache], complete: true),
            exclusions: CandidateExclusions())

        review.apply(.category(.dependencies))
        #expect(review.selected == [deps.id])
        #expect(!review.selected.contains(protectedDeps.id))

        // 类别预设是并集：再选测试缓存类，依赖项保留。
        review.apply(.category(.testCache))
        #expect(review.selected == [deps.id, cache.id])
        #expect(!review.selected.contains(protectedDeps.id))
        try expectReadbackAgrees(review)
    }

    // MARK: - 恢复推荐：手动调整后回到推荐集，不保留人工确认项

    @Test func restoreRecommendedDropsManualAdjustments() throws {
        let cache = fixture("cache", .testCache)
        let dependencies = fixture("node_modules", .dependencies)
        let build = fixture(".next", .build)
        var review = CandidateReview(
            report: .init(items: [cache, dependencies, build], complete: true),
            exclusions: CandidateExclusions())

        review.apply(.all)
        review.set(cache.id, selected: false)
        review.set(dependencies.id, selected: true)

        review.apply(.recommended)
        #expect(review.selected == [cache.id])
        #expect(!review.selected.contains(dependencies.id))
        #expect(!review.selected.contains(build.id))
        try expectReadbackAgrees(review)
    }

    // MARK: - 排除规则内的候选不进入选择与导出

    @Test func excludedCandidatesStayOutOfSelectionAndExport() throws {
        let deps = fixture("node_modules", .dependencies)
        let cache = fixture(".ruff_cache", .testCache)
        var exclusions = CandidateExclusions()
        exclusions.setCategory(.dependencies, excluded: true)
        var review = CandidateReview(
            report: .init(items: [deps, cache], complete: true), exclusions: exclusions)

        review.apply(.all)
        #expect(review.visibleItems.map { $0.id } == [cache.id])
        #expect(review.selectedItems.map { $0.id } == [cache.id])
        let markdown = try #require(review.markdownForSelectedItems())
        #expect(!markdown.contains(deps.id))
        #expect(!markdown.contains(deps.reason))
    }

    // MARK: - 新快照 / 会话重置从空选择开始

    @Test func freshSnapshotAndSessionResetStartEmpty() async throws {
        let project = try makeIsolatedProject()
        let report = try await CandidateScan.scan(project)

        let first = CandidateReviewSession(report: report, exclusions: CandidateExclusions())
        first.selectAllReviewable()
        #expect(!first.review.selected.isEmpty)

        // 同一报告的新会话不复带上一次选择。
        let second = CandidateReviewSession(report: report, exclusions: CandidateExclusions())
        #expect(second.review.selected.isEmpty)
        #expect(second.review.markdownForSelectedItems() == nil)

        first.resetSelection()
        #expect(first.review.selected.isEmpty)
        #expect(first.review.selectedItems.isEmpty)
        #expect(first.review.markdownForSelectedItems() == nil)
    }

    // MARK: - Fixtures / helpers

    private func expectReadbackAgrees(_ review: CandidateReview) throws {
        let itemIds = Set(review.selectedItems.map { $0.id })
        #expect(review.selected == itemIds, "selected 必须与 selectedItems 一致")
        let markdownPaths = pathSet(in: try #require(review.markdownForSelectedItems()))
        #expect(markdownPaths == itemIds, "Markdown 导出路径必须与已选清单一致")
    }

    private func makeIsolatedProject() throws -> URL {
        let fm = FileManager.default
        let anchor = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("f002-selection-\(UUID().uuidString)")
        let project = anchor.appendingPathComponent("project", isDirectory: true)
        try fm.createDirectory(at: project, withIntermediateDirectories: true)

        // 测试缓存（推荐项）。
        let ruffCache = project.appendingPathComponent(".ruff_cache", isDirectory: true)
        try fm.createDirectory(at: ruffCache, withIntermediateDirectories: true)
        try Data("cached".utf8).write(to: ruffCache.appendingPathComponent("cache.bin"))
        try Data().write(to: project.appendingPathComponent("ruff.toml"))

        // 依赖目录（人工确认项）：需要锁文件才进入依赖规则。
        let nodeModules = project.appendingPathComponent("node_modules", isDirectory: true)
        let depPackage = nodeModules.appendingPathComponent("dep", isDirectory: true)
        try fm.createDirectory(at: depPackage, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: depPackage.appendingPathComponent("index.js"))
        try Data("{}".utf8).write(to: project.appendingPathComponent("package.json"))
        try Data("{}".utf8).write(to: project.appendingPathComponent("package-lock.json"))

        // 构建产物（人工确认项）。
        let nextBuild = project.appendingPathComponent(".next", isDirectory: true)
        try fm.createDirectory(at: nextBuild, withIntermediateDirectories: true)
        try Data("build".utf8).write(to: nextBuild.appendingPathComponent("build.bin"))
        try Data().write(to: project.appendingPathComponent("next.config.js"))

        return project
    }

    private func fixture(_ name: String, _ category: CandidateScan.Category,
                         bytes: Int64 = 4096,
                         limitations: Set<CandidateScan.Limitation> = []) -> CandidateScan.Item {
        CandidateScan.Item(
            url: URL(fileURLWithPath: "/fixture/" + name), category: category,
            reason: "fixture-\(name)", matchedMarkers: ["fixture-marker-\(name)"],
            measuredBytes: bytes, limitations: limitations,
            evidence: .init(openHandles: .notObserved, gitTracking: .notInWorktree))
    }

    private func pathSet(in markdown: String) -> Set<String> {
        var paths: Set<String> = []
        for line in markdown.split(whereSeparator: \.isNewline) where line.hasPrefix("路径：") {
            let text = String(line.dropFirst("路径：".count))
            guard text.hasPrefix("\""), text.hasSuffix("\""), text.count >= 2 else { continue }
            paths.insert(String(text.dropFirst().dropLast()))
        }
        return paths
    }
}
