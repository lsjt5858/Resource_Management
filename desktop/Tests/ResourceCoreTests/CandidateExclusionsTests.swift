import Foundation
import Testing
@testable import ResourceCore

@Suite struct CandidateExclusionsTests {
    @Test func pathsMatchExactComponentsAndMacOSAliases() throws {
        var exclusions = CandidateExclusions()
        try exclusions.addPath("/tmp/project/cache")
        try exclusions.addPath("/private/var/project/cache")

        for path in ["/tmp/project/cache", "/private/tmp/project/cache/child",
                     "/var/project/cache", "/private/var/project/cache/child[1]"] {
            #expect(exclusions.excludes(URL(fileURLWithPath: path), category: .build))
        }
        for path in ["/tmp/project", "/tmp/project/cache-old/child", "/var/project/cache2",
                     "/tmp/project/Cache", "/unrelated/tmp/project/cache"] {
            #expect(!exclusions.excludes(URL(fileURLWithPath: path), category: .build))
        }
        #expect(!exclusions.excludes(try #require(URL(string: "https://example.org/tmp/project/cache")), category: .build))
    }

    @Test func pathsDeduplicateInInsertionOrderAndCanBeRemovedByAlias() throws {
        var exclusions = CandidateExclusions()
        try exclusions.addPath("/tmp//project/./cache/")
        try exclusions.addPath("/fixture/path with spaces ")
        let original = exclusions
        try exclusions.addPath("/private/tmp/project/cache")
        #expect(exclusions == original)
        #expect(exclusions.paths == ["/private/tmp/project/cache", "/fixture/path with spaces "])
        #expect(exclusions.excludes(URL(fileURLWithPath: "/fixture/path with spaces "), category: .build))
        #expect(!exclusions.excludes(URL(fileURLWithPath: "/fixture/path with spaces"), category: .build))

        exclusions.removePath("/tmp/project/cache/")
        exclusions.removePath("relative")
        #expect(exclusions.paths == ["/fixture/path with spaces "])
        try exclusions.addPath("/tmp/project/cache")
        #expect(exclusions.paths == ["/fixture/path with spaces ", "/private/tmp/project/cache"])
    }

    @Test func pathRulesMatchCombiningMarkChildButNotPrefixSibling() throws {
        var exclusions = CandidateExclusions()
        try exclusions.addPath("/fixture/caf\u{00E9}")
        let base = "/fixture/cafe\u{0301}"
        let root = URL(fileURLWithPath: base)
        let child = URL(fileURLWithPath: "\(base)/\u{0301}child/node_modules")
        let sibling = URL(fileURLWithPath: "\(base)-copy/\u{0301}child/node_modules")

        #expect(exclusions.excludes(root, category: .dependencies))
        #expect(exclusions.excludes(child, category: .dependencies))
        #expect(!exclusions.excludes(sibling, category: .dependencies))
    }

    @Test func pathRulesRejectDotDotAfterUnicodePrependScalar() throws {
        var exclusions = CandidateExclusions()
        let parent = "/fixture/parent\u{0600}"
        try exclusions.addPath(parent)
        let original = exclusions

        #expect(throws: (any Error).self) { try exclusions.addPath("\(parent)/../cache") }
        #expect(exclusions == original)
    }

    @Test(arguments: ["", " ", "/", "//./", "relative/cache", "~/cache", "file:///tmp/cache",
                      "/tmp/../cache", "/tmp/ca\0che"])
    func invalidPathDoesNotAlterRules(_ path: String) throws {
        var exclusions = CandidateExclusions()
        try exclusions.addPath("/fixture/keep")
        let original = exclusions

        #expect(throws: (any Error).self) { try exclusions.addPath(path) }
        #expect(exclusions == original)
    }

    @Test(arguments: [("release[2]", "release2"), ("*", "ordinary"), ("cach?", "cache"), ("{a,b}", "a")])
    func pathRulesMatchMetacharactersLiterally(_ literal: String, _ ordinary: String) throws {
        let excluded = URL(fileURLWithPath: "/fixture/\(literal)/node_modules")
        let unexcluded = URL(fileURLWithPath: "/fixture/\(ordinary)/node_modules")
        var rules = CandidateExclusions()
        try rules.addPath(excluded.path)
        let saved = try JSONEncoder().encode(rules)
        var loaded = try JSONDecoder().decode(CandidateExclusions.self, from: saved)

        #expect(loaded.excludes(excluded, category: .dependencies))
        #expect(loaded.excludes(excluded.appendingPathComponent("child"), category: .dependencies))
        #expect(!loaded.excludes(unexcluded, category: .dependencies))
        loaded.removePath(excluded.path)
        #expect(!loaded.excludes(excluded, category: .dependencies))
    }

    @Test func candidateExclusionCoversSelfAncestorDescendantAndSibling() throws {
        let candidate = URL(fileURLWithPath: "/fixture/node_modules")

        var pathOnly = CandidateExclusions()
        try pathOnly.addPath("/fixture/node_modules/keep.txt")
        // A descendant rule excludes the whole candidate at candidate level...
        #expect(pathOnly.excludesCandidate(candidate, category: .dependencies))
        // ...while the public one-way `excludes` still only matches ancestor/self.
        #expect(!pathOnly.excludes(candidate, category: .dependencies))
        #expect(pathOnly.excludesCandidate(URL(fileURLWithPath: "/fixture"), category: .dependencies))
        #expect(pathOnly.excludesCandidate(candidate, category: .dependencies))
        // Same-prefix sibling and an unrelated component stay visible.
        #expect(!pathOnly.excludesCandidate(URL(fileURLWithPath: "/fixture/node_modules-copy"), category: .dependencies))
        #expect(!pathOnly.excludesCandidate(URL(fileURLWithPath: "/fixture/other/node_modules"), category: .build))

        // A preset descendant path that does not exist on disk still excludes lexically.
        var missing = CandidateExclusions()
        try missing.addPath("/fixture/node_modules/missing.txt")
        #expect(missing.excludesCandidate(candidate, category: .dependencies))

        var categorized = CandidateExclusions()
        categorized.setCategory(.dependencies, excluded: true)
        #expect(categorized.excludesCandidate(candidate, category: .dependencies))
        #expect(!categorized.excludesCandidate(candidate, category: .build))
        #expect(!pathOnly.excludesCandidate(try #require(URL(string: "https://example.org/node_modules")), category: .dependencies))
    }

    @Test func pathAndCategoryRulesCanOverlap() throws {
        let cache = URL(fileURLWithPath: "/fixture/cache")
        let other = URL(fileURLWithPath: "/different-project/cache")
        var exclusions = CandidateExclusions()
        try exclusions.addPath(cache.path)
        exclusions.setCategory(.testCache, excluded: true)
        exclusions.setCategory(.testCache, excluded: true)
        #expect(exclusions.categories == [.testCache])
        #expect(exclusions.excludes(other, category: .testCache))
        #expect(!exclusions.excludes(other, category: .build))

        exclusions.removePath(cache.path)
        #expect(exclusions.excludes(cache, category: .testCache))
        exclusions.setCategory(.testCache, excluded: false)
        #expect(!exclusions.excludes(cache, category: .testCache))
    }

    @Test func storageUsesStableIdentifiersAndValidatesDecodedPaths() throws {
        let data = Data(#"{"paths":["/tmp/cache","/private/tmp/cache/","/fixture/other"],"categories":["testCache","build","dependencies","build"]}"#.utf8)
        let decoded = try JSONDecoder().decode(CandidateExclusions.self, from: data)
        #expect(decoded.paths == ["/private/tmp/cache", "/fixture/other"])
        #expect(decoded.categories == [.build, .dependencies, .testCache])

        let encoded = try JSONEncoder().encode(decoded)
        let payload = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(payload["schemaVersion"] as? Int == 1)
        #expect(payload["categories"] as? [String] == ["build", "dependencies", "testCache"])
        #expect(try JSONDecoder().decode(CandidateExclusions.self, from: encoded) == decoded)
        let invalid = Data(#"{"paths":["/tmp/../cache"],"categories":[]}"#.utf8)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(CandidateExclusions.self, from: invalid) }
    }

    @Test(arguments: [
        #"{"schemaVersion":2,"paths":[],"categories":[]}"#,
        #"{"schemaVersion":null,"paths":[],"categories":[]}"#,
        #"{"schemaVersion":"1","paths":[],"categories":[]}"#,
        #"{"schemaVersion":1,"paths":[],"categories":[],"futureRules":[]}"#,
        #"{"paths":[],"categories":[],"futureRules":[]}"#,
    ])
    func storageRejectsUnknownVersionsAndFields(_ json: String) {
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(CandidateExclusions.self, from: Data(json.utf8))
        }
    }

    @Test func persistedRulesSkipCandidateReadsAndCanBeRevokedOnRescan() async throws {
        let fm = FileManager.default
        let anchor = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("resource-exclusions-\(UUID())")
        try fm.createDirectory(at: anchor, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: anchor) }
        let project = anchor.appendingPathComponent("release[2]")
        let dependencies = project.appendingPathComponent("node_modules")
        let cache = project.appendingPathComponent(".pytest_cache")
        let linkedCache = project.appendingPathComponent(".ruff_cache")
        let contents = Data(repeating: 0x41, count: 8192)
        for candidate in [dependencies, cache, linkedCache] {
            try fm.createDirectory(at: candidate, withIntermediateDirectories: true)
            try contents.write(to: candidate.appendingPathComponent("data"))
        }
        for name in ["package.json", "package-lock.json", "pyproject.toml"] {
            try Data().write(to: project.appendingPathComponent(name))
        }
        let outside = anchor.appendingPathComponent("outside")
        try contents.write(to: outside)
        try fm.createSymbolicLink(at: linkedCache.appendingPathComponent("link"), withDestinationURL: outside)

        let baseline = try await CandidateScan.scan(project)
        #expect(baseline.items.map(\.url.path) == [dependencies.path, cache.path, linkedCache.path])
        let linkedItem = try #require(baseline.items.first(where: { $0.url.path == linkedCache.path }))
        #expect(linkedItem.limitations.contains(.protectedContent))
        #expect(!baseline.complete)

        let rulePath = linkedCache.path.hasPrefix("/private/var/")
            ? String(linkedCache.path.dropFirst("/private".count)) : linkedCache.path
        let saved = anchor.appendingPathComponent("exclusions.json")
        do {
            var exclusions = CandidateExclusions()
            try exclusions.addPath(rulePath)
            exclusions.setCategory(.dependencies, excluded: true)
            try JSONEncoder().encode(exclusions).write(to: saved)
        }
        var loaded = try JSONDecoder().decode(CandidateExclusions.self, from: Data(contentsOf: saved))
        let rescanned = try await CandidateScan.scan(project, excluding: loaded)
        #expect(rescanned.items.map(\.url.path) == [cache.path])
        #expect(rescanned.items.first?.measuredBytes == baseline.items.first(where: { $0.url.path == cache.path })?.measuredBytes)
        #expect(rescanned.complete)

        loaded.setCategory(.testCache, excluded: true)
        loaded.removePath(rulePath)
        let allExcluded = try await CandidateScan.scan(project, excluding: loaded)
        #expect(allExcluded.items.isEmpty)
        #expect(allExcluded.complete)

        loaded.setCategory(.testCache, excluded: false)
        let restored = try await CandidateScan.scan(project, excluding: loaded)
        #expect(restored.items.map(\.url.path) == [cache.path, linkedCache.path])
        #expect(!restored.complete)
        #expect(try Data(contentsOf: linkedCache.appendingPathComponent("data")) == contents)
        #expect(try Data(contentsOf: outside) == contents)
    }

    @Test func nestedPathRuleSkipsWholeCandidateBeforeMeasurementAndRevocationRestores() async throws {
        let fm = FileManager.default
        let anchor = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("resource-nested-exclusion-\(UUID())")
        try fm.createDirectory(at: anchor, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: anchor) }

        let project = anchor.appendingPathComponent("project")
        let dependencies = project.appendingPathComponent("node_modules")
        let nested = dependencies.appendingPathComponent("keep.txt")
        let retainedFile = dependencies.appendingPathComponent("pkg/index.js")
        let cache = project.appendingPathComponent(".pytest_cache")
        try fm.createDirectory(at: dependencies.appendingPathComponent("pkg"), withIntermediateDirectories: true)
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)

        let excludedContent = Data(repeating: 0x45, count: 4096)
        let retainedContent = Data(repeating: 0x46, count: 8192)
        let cacheContent = Data(repeating: 0x47, count: 2048)
        try excludedContent.write(to: nested)
        try retainedContent.write(to: retainedFile)
        try cacheContent.write(to: cache.appendingPathComponent("data"))
        for name in ["package.json", "package-lock.json", "pyproject.toml"] {
            try Data().write(to: project.appendingPathComponent(name))
        }

        var rules = CandidateExclusions()
        try rules.addPath(nested.path)

        let report = try await CandidateScan.scan(project, excluding: rules)
        #expect(report.items.map(\.url.path).filter { $0.hasSuffix("/project/.pytest_cache") }.count == 1)
        #expect(!report.items.contains { $0.url.path.hasSuffix("/project/node_modules") })

        var review = CandidateReview(report: report, exclusions: rules)
        #expect(review.visibleItems.allSatisfy { !$0.url.path.hasSuffix("/project/node_modules") })
        review.apply(.all)
        let markdown = try #require(review.markdownForSelectedItems())
        #expect(!markdown.contains("node_modules"))
        #expect(try Data(contentsOf: nested) == excludedContent)
        #expect(try Data(contentsOf: retainedFile) == retainedContent)

        rules.removePath(nested.path)
        let restored = try await CandidateScan.scan(project, excluding: rules)
        #expect(restored.items.contains { $0.url.path.hasSuffix("/project/node_modules") })
    }

    @Test func reviewRemovesSelectionsImmediatelyAndPresetsOnlyUseVisibleItems() throws {
        let excludedCache = item("cache", .testCache)
        let dependencies = item("dependencies", .dependencies)
        let keptCache = item("cache-copy", .testCache)
        let protected = item("partial", .testCache, limitations: [.protectedContent])
        let report = CandidateScan.Report(items: [excludedCache, dependencies, keptCache, protected], complete: true)
        var review = CandidateReview(report: report)
        review.apply(.all)
        #expect(review.selectedItems.map(\.id) == [excludedCache.id, dependencies.id, keptCache.id])

        var exclusions = CandidateExclusions()
        try exclusions.addPath(excludedCache.id)
        exclusions.setCategory(.dependencies, excluded: true)
        review.updateExclusions(exclusions)
        #expect(review.visibleItems.map(\.id) == [keptCache.id, protected.id])
        #expect(review.selected == [keptCache.id])
        #expect(review.selectedItems.map(\.id) == [keptCache.id])
        #expect(review.selectedEstimatedBytes == keptCache.measuredBytes)

        review.apply(.none)
        review.set(excludedCache.id, selected: true)
        review.set(dependencies.id, selected: true)
        review.set(protected.id, selected: true)
        review.apply(.category(.dependencies))
        #expect(review.selected.isEmpty)
        review.apply(.category(.testCache))
        #expect(review.selected == [keptCache.id])
        review.apply(.recommended)
        #expect(review.selected == [keptCache.id])
        review.apply(.all)
        #expect(review.selected == [keptCache.id])

        var reopened = CandidateReview(report: report, exclusions: exclusions)
        #expect(reopened.visibleItems.map(\.id) == review.visibleItems.map(\.id))
        #expect(reopened.selected.isEmpty)
        reopened.apply(.all)
        #expect(reopened.selected == [keptCache.id])
        review.updateExclusions(CandidateExclusions())
        #expect(review.visibleItems.map(\.id) == report.items.map(\.id))
        #expect(review.selected == [keptCache.id])
    }

    @Test func nestedRuleRemovesWholeCandidateFromReviewAndExportImmediately() throws {
        let dependencies = item("node_modules", .dependencies)
        let sibling = item("node_modules-copy", .dependencies)
        let cache = item("cache", .testCache)
        let report = CandidateScan.Report(items: [dependencies, sibling, cache], complete: true)
        var review = CandidateReview(report: report)
        review.apply(.all)
        #expect(review.selected == [dependencies.id, sibling.id, cache.id])

        var rules = CandidateExclusions()
        try rules.addPath("/fixture/node_modules/keep.txt")
        review.updateExclusions(rules)
        #expect(review.visibleItems.map(\.id) == [sibling.id, cache.id])
        #expect(review.selected == [sibling.id, cache.id])
        let markdown = try #require(review.markdownForSelectedItems())
        let pathLines = markdown.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("路径：") }.map(String.init)
        #expect(pathLines == ["路径：\"\(sibling.id)\"", "路径：\"\(cache.id)\""])
    }

    private func item(_ name: String, _ category: CandidateScan.Category,
                      limitations: Set<CandidateScan.Limitation> = []) -> CandidateScan.Item {
        CandidateScan.Item(url: URL(fileURLWithPath: "/fixture/" + name), category: category,
                           reason: "fixture", matchedMarkers: ["fixture"], measuredBytes: 4096, limitations: limitations,
                           evidence: .init(openHandles: .notObserved, gitTracking: .notInWorktree))
    }
}
