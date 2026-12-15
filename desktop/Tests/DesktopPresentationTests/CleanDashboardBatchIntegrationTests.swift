#if DEBUG
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

/// Drives the real Dashboard folder completion, scan, review handlers, clipboard
/// sender and refresh generation. No file importer, visible window or general
/// pasteboard is used; only test-owned data is created.
@MainActor @Test func mountedCleanDashboardSelectionExportRefresh() async throws {
    let app = NSApplication.shared
    _ = app.setActivationPolicy(.prohibited)
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("clean-dashboard-\(UUID())")
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    for name in ["package.json", "package-lock.json", "ruff.toml"] { try Data().write(to: dir.appendingPathComponent(name)) }
    for name in ["node_modules", ".ruff_cache"] {
        let sub = dir.appendingPathComponent(name)
        try fm.createDirectory(at: sub, withIntermediateDirectories: false)
        try Data("retained".utf8).write(to: sub.appendingPathComponent("keep"))
    }
    let defaults = try #require(UserDefaults(suiteName: "clean.dashboard.\(UUID())"))
    let preferences = CandidateExclusionPreferences(defaults: defaults)
    var dashboard = Dashboard(exclusionPreferences: preferences, initialPage: .preferencesGeneral)
    var latest: CleanDashboardPage?
    var settings: AuxiliaryPage?
    var rulesPanel: CandidateExclusionsView?
    var choose: ((URL) -> Void)?
    dashboard.observeAuxiliary = { settings = $0 }
    dashboard.observeExclusions = { rulesPanel = $0 }
    dashboard.observeClean = { page, finish in latest = page; choose = finish }
    let frame = CGRect(x: 0, y: 0, width: 840, height: 650)
    let host = NSHostingView(rootView: dashboard.frame(width: frame.width, height: frame.height))
    let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    func until(_ ready: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(15)
        while !ready() {
            host.layoutSubtreeIfNeeded()
            guard ContinuousClock.now < end else { throw CocoaError(.coderValueNotFound) }
            try await Task.sleep(for: .milliseconds(25))
        }
    }
    try await until { settings?.page == .preferencesGeneral }
    let settingsPage = try #require(settings)
    let manageExclusions = try #require(SettingsAuxiliaryView.generalSections.flatMap(\.rows)
        .first { $0.title == "不清理的项目" })
    manageExclusions.performRuleManagement(settingsPage.openExclusions)
    try await until { rulesPanel != nil }
    #expect(latest == nil || latest?.candidateRoot == nil)
    rulesPanel?.close()
    settingsPage.navigate(.clean)
    try await until { choose != nil }; choose?(dir)
    try await until { latest?.candidates != nil && latest?.busy == false }
    let first = try #require(latest?.candidates)
    let total = Set(first.review.visibleItems.map(\.id))
    #expect(total.count == 2)
    first.applyRecommended(); let rec = first.review.selected
    #expect(rec == [dir.appendingPathComponent(".ruff_cache").path])
    first.selectAllReviewable(); #expect(first.review.selected == total && total != rec)
    first.clearSelection(); first.selectCategory(.dependencies)
    #expect(first.review.selected == [dir.appendingPathComponent("node_modules").path])
    first.setItem(withID: dir.appendingPathComponent("node_modules").path, selected: false)
    #expect(first.review.selected.isEmpty)
    first.applyRecommended(); #expect(first.review.selected == rec)
    let board = NSPasteboard(name: .init("clean.dashboard.\(UUID())")); defer { board.releaseGlobally() }
    let sender = CandidateReviewMarkdownPasteboardSender(pasteboard: board)
    let summary = CandidateReviewSummaryView(session: first, selectionRevision: first.selectionRevision, sender: sender)
    #expect(summary.exportSelectedMarkdown() == .copied)
    let output = try #require(board.string(forType: .string))
    #expect(output.contains(".ruff_cache") && !output.contains("node_modules") && output.contains("不是删除授权"))
    let seq = board.changeCount
    latest?.onRefresh()
    try await until { latest?.candidates != nil && latest?.candidates !== first && latest?.busy == false }
    #expect(latest?.candidates?.review.selected.isEmpty == true)
    #expect(summary.exportSelectedMarkdown() == .nothingToCopy && board.changeCount == seq)
    latest?.onRefresh(); latest?.onStop()
    try await until { latest?.busy == false && latest?.candidates == nil }
    #expect(latest?.interruption == .cancelled)
    #expect(summary.exportSelectedMarkdown() == .nothingToCopy && board.changeCount == seq)
    #expect(try Data(contentsOf: dir.appendingPathComponent(".ruff_cache/keep")) == Data("retained".utf8))
    #expect(!window.isVisible && !app.isActive)
    latest?.onRefresh()
    try await until { latest?.candidates != nil && latest?.busy == false }
    let beforeRule = try #require(latest?.candidates)
    beforeRule.selectAllReviewable()
    let modules = dir.appendingPathComponent("node_modules")
    latest?.onOpenExclusions()
    try await until { rulesPanel != nil }
    let panel = try #require(rulesPanel)
    let revision = preferences.revision
    #expect(!panel.addManualPath("../unsafe"))
    #expect(preferences.revision == revision)
    let protected = modules.appendingPathComponent("keep").path
    #expect(panel.addManualPath(protected))
    try await until { !beforeRule.review.selected.contains(modules.path) }
    let persisted = try #require(CandidateExclusionPreferences(defaults: defaults).rules)
    #expect(persisted.paths.count == 1)
    #expect(persisted.excludes(URL(fileURLWithPath: protected), category: .dependencies))
    #expect(!persisted.excludes(modules, category: .dependencies))
    panel.setCategory(.testCache, excluded: true)
    latest?.onRefresh()
    try await until { latest?.candidates != nil && latest?.candidates !== beforeRule && latest?.busy == false }
    let excluded = try #require(latest?.candidates)
    #expect(excluded.review.report.items.isEmpty)
    panel.revokePath(protected)
    panel.setCategory(.testCache, excluded: false)
    #expect(excluded.review.visibleItems.isEmpty)
    latest?.onRefresh()
    try await until { latest?.candidates != nil && latest?.candidates !== excluded && latest?.busy == false }
    #expect(Set(latest?.candidates?.review.visibleItems.map(\.id) ?? []) == total)
    #expect(try Data(contentsOf: modules.appendingPathComponent("keep")) == Data("retained".utf8))
    #expect(!window.isVisible && !app.isActive)
}
#endif
