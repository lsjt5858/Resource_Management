import Foundation
import Testing
@testable import ResourceCore

@Suite struct CandidateReviewMarkdownTests {
    @Test func exportsOnlyCurrentSelectionInReportOrder() throws {
        let dependencies = item("依赖 project/node_modules", .dependencies, bytes: 12_345,
                                reason: "同目录检测到依赖锁文件。", markers: ["package.json", "pnpm-lock.yaml"])
        let unselected = item("unselected-build", .build)
        let cache = item("cache", .testCache, bytes: Int64.max)
        let protected = item("protected-cache", .testCache, limitations: [.unreadable])
        var review = CandidateReview(report: .init(items: [dependencies, unselected, cache, protected], complete: true))
        review.set(cache.id, selected: true)
        review.set(protected.id, selected: true)
        review.set(dependencies.id, selected: true)

        let markdown = try #require(review.markdownForSelectedItems())
        #expect(pathLines(in: markdown) == ["路径：\"\(dependencies.id)\"", "路径：\"\(cache.id)\""])
        #expect(markdown.contains("扫描状态：complete（完整）"))
        #expect(markdown.contains("仅供审查，不是删除授权"))
        #expect(markdown.contains("""
            路径："/fixture/依赖 project/node_modules"
            类别："依赖目录"
            审查风险："需人工确认"
            估算占用：12345 字节
            识别规则："同目录检测到依赖锁文件。"
            命中的项目标记：["package.json", "pnpm-lock.yaml"]
            """))
        #expect(markdown.contains("审查风险：\"建议优先审查\""))
        #expect(markdown.contains("估算占用：9223372036854775807 字节"))
        #expect(!markdown.contains(unselected.id))
        #expect(!markdown.contains(protected.id))

        review.set(cache.id, selected: false)
        #expect(pathLines(in: try #require(review.markdownForSelectedItems())) == ["路径：\"\(dependencies.id)\""])
        review.apply(.none)
        #expect(review.markdownForSelectedItems() == nil)
    }

    @Test func rescanStartsWithNoExportEvenForPreviouslySelectedPath() async throws {
        let fm = FileManager.default
        let project = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("markdown-review-\(UUID())")
        try fm.createDirectory(at: project, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: project) }
        try fm.createDirectory(at: project.appendingPathComponent(".ruff_cache"), withIntermediateDirectories: false)
        try Data().write(to: project.appendingPathComponent("ruff.toml"))

        var review = CandidateReview(report: try await CandidateScan.scan(project))
        #expect(review.markdownForSelectedItems() == nil)
        review.apply(.all)
        let first = try #require(review.markdownForSelectedItems())
        #expect(first.contains("命中的项目标记：[\"ruff.toml\"]"))

        try Data().write(to: project.appendingPathComponent("pyproject.toml"))
        review = CandidateReview(report: try await CandidateScan.scan(project))
        #expect(review.markdownForSelectedItems() == nil)
        review.apply(.all)
        let second = try #require(review.markdownForSelectedItems())
        #expect(pathLines(in: first) == pathLines(in: second))
        #expect(second.contains("命中的项目标记：[\"pyproject.toml\", \"ruff.toml\"]"))
    }

    @Test func pathAndCategoryExclusionsRemoveAllTheirEvidenceFromExport() throws {
        let byPath = item("hidden-project/cache", .testCache, reason: "private-path-reason",
                          markers: ["private-path-marker"])
        let byCategory = item("other-project/node_modules", .dependencies, reason: "private-category-reason",
                              markers: ["private-category-marker"])
        let kept = item("hidden-project-copy/cache", .testCache)
        var review = CandidateReview(report: .init(items: [byPath, byCategory, kept], complete: true))
        review.apply(.all)
        #expect(pathLines(in: try #require(review.markdownForSelectedItems())).count == 3)

        let ruleOnlyPath = "/fixture/rule-only-secret"
        var exclusions = CandidateExclusions()
        try exclusions.addPath("/fixture/hidden-project")
        try exclusions.addPath(ruleOnlyPath)
        exclusions.setCategory(.dependencies, excluded: true)
        review.updateExclusions(exclusions)
        let markdown = try #require(review.markdownForSelectedItems())
        #expect(pathLines(in: markdown) == ["路径：\"\(kept.id)\""])
        for hidden in [byPath, byCategory] {
            #expect(!markdown.contains(hidden.id))
            #expect(!markdown.contains(hidden.reason))
            #expect(hidden.matchedMarkers.allSatisfy { !markdown.contains($0) })
        }
        #expect(!markdown.contains(ruleOnlyPath))
        review.apply(.all)
        #expect(review.markdownForSelectedItems() == markdown)
    }

    @Test func partialScanUsesManualRiskAndRechecksProtectionForEachItem() throws {
        let cache = item("cache", .testCache, reason: "reviewable-cache-evidence")
        // An item with the same selected path must still pass its own risk check.
        let protected = item("cache", .testCache, reason: "protected-copy-evidence",
                             markers: ["protected-copy-marker"], limitations: [.budget])
        var review = CandidateReview(report: .init(items: [cache, protected], complete: false))
        review.apply(.recommended)
        #expect(review.markdownForSelectedItems() == nil)
        review.apply(.all)

        let markdown = try #require(review.markdownForSelectedItems())
        #expect(pathLines(in: markdown) == ["路径：\"\(cache.id)\""])
        #expect(markdown.contains("扫描状态：partial（不完整）"))
        #expect(markdown.contains("仅供审查，不是删除授权"))
        #expect(markdown.contains("审查风险：\"需人工确认\""))
        #expect(!markdown.contains("建议优先审查"))
        #expect(markdown.contains(cache.reason))
        #expect(!markdown.contains(protected.reason))
        #expect(!markdown.contains("protected-copy-marker"))
    }

    @Test func hostileFieldsStayInsideOneLanguageFreeCodeBlock() throws {
        let hostile = "项目 名\r\n```\n# 假标题\r- 假清单\u{85}1. 假编号\u{2028}~~~\u{2029}```sh\t\u{1B}\u{7F}\u{202E}\u{2066}\"\\u{A}"
        let encoded = #"项目 名\u{D}\u{A}\u{60}\u{60}\u{60}\u{A}# 假标题\u{D}- 假清单\u{85}1. 假编号\u{2028}~~~\u{2029}\u{60}\u{60}\u{60}sh\u{9}\u{1B}\u{7F}\u{202E}\u{2066}\"\\u{A}"#
        let candidate = item(hostile, .testCache, reason: hostile, markers: [hostile, "普通 标记"])
        var review = CandidateReview(report: .init(items: [candidate], complete: true))
        review.apply(.all)

        let markdown = try #require(review.markdownForSelectedItems())
        #expect(pathLines(in: markdown) == ["路径：\"/fixture/\(encoded)\""])
        #expect(markdown.contains("识别规则：\"\(encoded)\""))
        #expect(markdown.contains("命中的项目标记：[\"\(encoded)\", \"普通 标记\"]"))
        let unsafeScalars = "\r\u{85}\u{2028}\u{2029}\t\u{1B}\u{7F}\u{202E}\u{2066}".unicodeScalars
        #expect(!markdown.unicodeScalars.contains(where: { unsafeScalars.contains($0) }))
        #expect(markdown.components(separatedBy: "```").count == 3)

        let parsed = try AttributedString(markdown: markdown, options: .init(interpretedSyntax: .full))
        let blocks = parsed.runs.compactMap { $0.presentationIntent?.components.first }
        #expect(blocks.map(\.kind) == [.header(level: 1), .paragraph, .codeBlock(languageHint: nil)])
    }

    private func item(_ name: String, _ category: CandidateScan.Category, bytes: Int64 = 4096,
                      reason: String = "fixture", markers: [String] = ["fixture"],
                      limitations: Set<CandidateScan.Limitation> = []) -> CandidateScan.Item {
        CandidateScan.Item(url: URL(fileURLWithPath: "/fixture/" + name), category: category,
                           reason: reason, matchedMarkers: markers, measuredBytes: bytes, limitations: limitations,
                           evidence: .init(openHandles: .notObserved, gitTracking: .notInWorktree))
    }

    private func pathLines(in markdown: String) -> [String] {
        markdown.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("路径：") }.map(String.init)
    }
}
