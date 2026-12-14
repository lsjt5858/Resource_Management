import Foundation
import Testing
@testable import ResourceCore

private func item(_ name: String, _ category: CandidateScan.Category, _ bytes: Int64 = 4096,
                  limitations: Set<CandidateScan.Limitation> = []) -> CandidateScan.Item {
    CandidateScan.Item(url: URL(fileURLWithPath: "/fixture/" + name), category: category,
                       reason: "fixture", matchedMarkers: ["fixture"], measuredBytes: bytes, limitations: limitations,
                       evidence: .init(openHandles: .notObserved, gitTracking: .notInWorktree))
}

@Test func reviewPresetsAndSingleSelectionRespectIncompleteItems() {
    let cache = item("cache", .testCache)
    let dependencies = item("deps", .dependencies, 8192)
    let build = item("build", .build)
    let protected = item("partial-cache", .testCache, limitations: [.protectedContent])
    var review = CandidateReview(report: .init(items: [dependencies, build, cache, protected], complete: true))
    #expect(review.selected.isEmpty)
    #expect(review.risk(for: cache) == .recommended)
    #expect(review.risk(for: dependencies) == .manual)
    #expect(review.risk(for: protected) == .protected)
    review.apply(.recommended)
    #expect(review.selected == [cache.id])
    review.apply(.category(.dependencies))
    #expect(review.selected == [cache.id, dependencies.id])
    #expect(review.selectedEstimatedBytes == 12_288)
    review.set(protected.id, selected: true)
    review.set("/unrecognized", selected: true)
    #expect(review.selected == [cache.id, dependencies.id])
    review.apply(.all)
    #expect(review.selectedItems.map(\.id) == [dependencies.id, build.id, cache.id])
    review.set(build.id, selected: false)
    #expect(!review.selected.contains(build.id))
    review.apply(.none)
    #expect(review.selectedItems.isEmpty)
    #expect(review.selectedEstimatedBytes == 0)
}

@Test func partialReportWithholdsRecommendationsAndNewSnapshotStartsEmpty() {
    let cache = item("cache", .testCache)
    var first = CandidateReview(report: .init(items: [cache], complete: true))
    first.apply(.all)
    var second = CandidateReview(report: .init(items: [cache], complete: false))
    #expect(!first.selected.isEmpty && second.selected.isEmpty)
    #expect(second.risk(for: cache) == .manual)
    second.apply(.recommended)
    #expect(second.selected.isEmpty)
    second.set(cache.id, selected: true)
    #expect(second.selected == [cache.id])
}

@Test func selectedItemsDropProtectedDuplicateOfReviewablePath() {
    let reviewable = item("cache", .testCache, 4096)
    let protectedCopy = item("cache", .testCache, 8192, limitations: [.budget])
    var review = CandidateReview(report: .init(items: [reviewable, protectedCopy], complete: false))
    review.apply(.all)
    #expect(review.selected == [reviewable.id])
    #expect(review.selectedItems.map(\.id) == [reviewable.id])
    #expect(review.selectedEstimatedBytes == 4096)
}

@Test func exclusionsClearSelectionWhenOnlyAProtectedRowWithTheSameIDRemains() {
    let reviewable = item("cache", .testCache)
    let protectedCopy = item("cache", .dependencies, limitations: [.budget])
    var review = CandidateReview(report: .init(items: [reviewable, protectedCopy], complete: false))
    review.apply(.all)
    #expect(review.selected == [reviewable.id])
    var exclusions = CandidateExclusions()
    exclusions.setCategory(.testCache, excluded: true)
    review.updateExclusions(exclusions)
    #expect(review.visibleItems.map(\.id) == [protectedCopy.id])
    #expect(review.selected.isEmpty)
    #expect(review.selectedItems.isEmpty)
}

@Test func reviewSummaryDoesNotOverflow() {
    let a = item("a", .testCache, Int64.max)
    let b = item("b", .testCache, 1)
    var review = CandidateReview(report: .init(items: [a, b], complete: true))
    review.apply(.all)
    #expect(review.selectedEstimatedBytes == nil)
}

@Test func scannerReportsExactMarkersAndProtectedContent() async throws {
    let fm = FileManager.default
    let anchor = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("resource-evidence-\(UUID())")
    try fm.createDirectory(at: anchor, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: anchor) }
    let root = anchor.appendingPathComponent("project")
    let cache = root.appendingPathComponent(".ruff_cache")
    try fm.createDirectory(at: cache, withIntermediateDirectories: true)
    let marker = root.appendingPathComponent("ruff.toml")
    let external = anchor.appendingPathComponent("outside")
    let contents = Data("leave unchanged".utf8)
    try Data().write(to: marker)
    try contents.write(to: external)
    try fm.createSymbolicLink(at: cache.appendingPathComponent("alias"), withDestinationURL: external)
    let report = try await CandidateScan.scan(root)
    let found = try #require(report.items.first)
    #expect(report.items.count == 1)
    #expect(found.matchedMarkers == ["ruff.toml"])
    #expect(found.limitations.contains(.protectedContent))
    #expect(!found.complete && !report.complete)
    #expect(CandidateReview(report: report).risk(for: found) == .protected)
    #expect(try Data(contentsOf: external) == contents)
}
