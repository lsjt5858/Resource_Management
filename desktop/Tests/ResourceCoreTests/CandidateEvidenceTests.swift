import Foundation
import Testing
@testable import ResourceCore

@Suite struct CandidateEvidenceTests {
    @Test func openFileKeepsCandidateOutOfEverySelectionUntilRescan() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = try makeCache(".ruff_cache", in: root)
        let file = cache.appendingPathComponent("打开的文件\n.txt")
        let original = Data("keep this content".utf8)
        try original.write(to: file)
        let handle = try FileHandle(forReadingFrom: file)
        var isOpen = true
        defer { if isOpen { try? handle.close() } }

        var review = CandidateReview(report: try await CandidateScan.scan(root))
        let held = try #require(review.visibleItems.first)
        #expect(held.complete)
        #expect(review.retentionNote(for: held).contains("发现打开项"))
        expectRetained(held, in: &review)

        try handle.close()
        isOpen = false
        review = CandidateReview(report: try await CandidateScan.scan(root))
        let released = try #require(review.visibleItems.first)
        #expect(review.risk(for: released) == .recommended)
        #expect(review.selected.isEmpty)
        review.apply(.recommended)
        let markdown = try #require(review.markdownForSelectedItems())
        #expect(markdown.contains("进程占用：\"本次在可见的当前用户进程中未发现打开项\""))
        #expect(markdown.contains("Git 跟踪：\"未发现包含此项目的 Git 工作树\""))
        #expect(try Data(contentsOf: file) == original)
    }

    @Test func parentGitIndexRetainsTrackedCacheAndLeavesNamesakeSiblingReviewable() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("项目 [a]\n café")
        let tracked = try makeCache(".ruff_cache", in: project)
        let untracked = try makeCache(".mypy_cache", in: project)
        let namesake = try makeCache(".mypy_cache-old", in: project)
        let original = Data("tracked fixture".utf8)
        let name = "\u{0301}item\n.txt"
        for dir in [tracked, untracked, namesake] { try original.write(to: dir.appendingPathComponent(name)) }
        try git(["init", "--quiet"], in: root)
        try git(["add", "--", tracked.path, namesake.path], in: root)
        let index = root.appendingPathComponent(".git/index")
        let originalIndex = try Data(contentsOf: index)

        var review = CandidateReview(report: try await CandidateScan.scan(project))
        let trackedItem = try #require(review.visibleItems.first { $0.url == tracked })
        let untrackedItem = try #require(review.visibleItems.first { $0.url == untracked })
        #expect(review.retentionNote(for: trackedItem).contains("Git 已跟踪"))
        #expect(review.risk(for: trackedItem) == .protected)
        #expect(review.risk(for: untrackedItem) == .recommended)
        review.apply(.all)
        let markdown = try #require(review.markdownForSelectedItems())
        #expect(review.selected == [untrackedItem.id])
        #expect(markdown.contains("Git 跟踪：\"未在 Git 索引中发现跟踪项\""))
        #expect(!markdown.contains(".ruff_cache"))
        #expect(!markdown.contains(".mypy_cache-old"))
        #expect(try Data(contentsOf: index) == originalIndex)
        #expect(try Data(contentsOf: tracked.appendingPathComponent(name)) == original)
    }

    @Test func invalidGitMetadataIsUnknownRatherThanUntracked() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try makeCache(".ruff_cache", in: root)
        let gitfile = root.appendingPathComponent(".git")
        let invalid = Data("not a Git worktree".utf8)
        try invalid.write(to: gitfile)

        var review = CandidateReview(report: try await CandidateScan.scan(root))
        let unknown = try #require(review.visibleItems.first)
        #expect(unknown.complete)
        #expect(review.retentionNote(for: unknown).contains("无法核实 Git 跟踪"))
        expectRetained(unknown, in: &review)
        #expect(try Data(contentsOf: gitfile) == invalid)
    }

    private func expectRetained(_ item: CandidateScan.Item, in review: inout CandidateReview) {
        #expect(review.risk(for: item) == .protected)
        for scope: CandidateReview.Scope in [.recommended, .all, .category(item.category)] {
            review.apply(scope)
            #expect(review.selected.isEmpty)
        }
        review.set(item.id, selected: true)
        #expect(review.selected.isEmpty)
        #expect(review.markdownForSelectedItems() == nil)
    }

    private func makeRoot() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("candidate-evidence-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        return dir
    }

    private func makeCache(_ name: String, in root: URL) throws -> URL {
        let cache = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("pyproject.toml"))
        return cache
    }

    private func git(_ arguments: [String], in root: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["git", "-C", root.path] + arguments
        process.environment = ["GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
                               "GIT_TERMINAL_PROMPT": "0"]
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
    }
}
