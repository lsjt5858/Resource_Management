#if DEBUG
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

/// F035/F040 · 真实离屏 Dashboard 集成：受控目录走真实只读扫描，复制命令写入
/// 测试自持命名粘贴板（不碰通用粘贴板），头部「前往清理审查」走真实 `navigate(.clean)`
/// 落到既有审查页；本用例不运行任何清理，也不打开 Finder。
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["MOLE_F036_BINARY_ROOT"] != nil, "Requires the isolated analyze backend")) func mountedDiskDashboardCopiesCommandAndNavigatesToCleanReview() async throws {
    let app = NSApplication.shared
    _ = app.setActivationPolicy(.prohibited)
    let fm = FileManager.default

    let dir = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("b035-disk-\(UUID().uuidString)")
    let docs = dir.appendingPathComponent("docs")
    try fm.createDirectory(at: docs, withIntermediateDirectories: true)
    try Data("payload".utf8).write(to: dir.appendingPathComponent("note.txt"))
    defer { try? fm.removeItem(at: dir) }

    let defaults = try #require(UserDefaults(suiteName: "b035.dashboard.\(UUID())"))
    let preferences = CandidateExclusionPreferences(defaults: defaults)
    let cli = ReadOnlyCLI(root: URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["MOLE_F036_BINARY_ROOT"])))

    let board = NSPasteboard(name: .init("b035.cmd.\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    let sender = DiskCommandPasteboardSender(pasteboard: board)
    let generalChangeBefore = NSPasteboard.general.changeCount

    var dashboard = Dashboard(exclusionPreferences: preferences, initialPage: .disk)
    dashboard.readOnlyCLIOverride = cli
    dashboard.commandSenderOverride = sender

    var mountedPage: DashboardDiskPage?
    var choose: ((URL) -> Void)?
    var cleanPage: CleanDashboardPage?
    dashboard.observeDisk = { page, finish in mountedPage = page; choose = finish }
    dashboard.observeClean = { page, _ in cleanPage = page }

    let frame = CGRect(x: 0, y: 0, width: 900, height: 1100)
    let host = NSHostingView(rootView: dashboard.frame(width: frame.width, height: frame.height))
    let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }

    func until(_ step: String, _ ready: () -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(30)
        while !ready() {
            host.layoutSubtreeIfNeeded()
            guard ContinuousClock.now < limit else {
                Issue.record("\(step); page=\(mountedPage != nil) busy=\(String(describing: mountedPage?.busy)) report=\(mountedPage?.report != nil) clean=\(cleanPage != nil)")
                throw CocoaError(.coderValueNotFound)
            }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    // 选择受控目录并等待真实只读扫描回结果。
    try await until("picker callback") { choose != nil }
    let finishPick: (URL) -> Void = try #require(choose)
    finishPick(dir)
    try await until("scan result") { mountedPage?.report != nil && mountedPage?.busy == false }

    let page = try #require(mountedPage)
    let report = try #require(page.report)
    let entry = try #require(report.entries?.first(where: { $0.is_dir && $0.path == docs.path }))

    // 复制到命名粘贴板；命令目标与页面复核目标同一路径。
    page.copyCommand(entry.path, report: report)
    let expected = try #require(DiskReadOnlyCommand.analyzeCommand(for: entry.path))
    let copied = try #require(board.string(forType: .string))
    #expect(copied == expected)
    // 通用粘贴板未被本路径写入。
    #expect(NSPasteboard.general.changeCount == generalChangeBefore)

    // 头部按钮走真实导航到既有清理审查页；不触发清理扫描。
    page.onOpenCleanReview?()
    try await until("clean review page") { cleanPage != nil }
    #expect(cleanPage?.candidates == nil)

    #expect(!window.isVisible && !app.isActive)
}
#endif
