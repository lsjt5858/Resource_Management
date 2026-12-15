import Foundation
import ResourceCore
import SwiftUI
import Testing
@testable import ResourceManagement

// F035/F040 · 离屏契约：面包屑上溯守卫、只读命令复制（仅复制不运行、不打开访达）、
// 跳转既有清理审查。夹具使用临时真实目录；不激活窗口、不读取宿主目录、不写通用粘贴板。

private final class RecordingCommandSender: DiskCommandSending {
    var commands: [String] = []
    func copy(_ command: String) -> Bool {
        commands.append(command)
        return true
    }
}

@MainActor
@Suite struct DiskBreadcrumbCommandF035F040Tests {

    @Test func breadcrumbReturnsToRootOnlyWhenGuardAndRevisionHold() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("f035-\(UUID().uuidString)")
        let child = root.appendingPathComponent("child")
        try fm.createDirectory(at: child, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let fixture = try makeFixture(root: root, child: child)
        let report = try #require(fixture.presentation.report)
        let page = fixture.makePage(report: report)

        // 代次有效：点击根分段回到根目录，复用既有 onPick 重新扫描入口。
        page.breadcrumbAction(root)()
        #expect(fixture.choices == [root.path])

        // 刷新使旧代次失效：旧面包屑动作被拒绝。
        fixture.presentation.invalidateReportActions()
        page.breadcrumbAction(root)()
        #expect(fixture.choices == [root.path])

        // 根之外的候选即使构造为 URL，也在祖先/边界复核处被拒绝。
        let outside = URL(fileURLWithPath: "/private/tmp")
        page.breadcrumbAction(outside)()
        #expect(fixture.choices == [root.path])
    }

    @Test func copyCommandCopiesReadOnlyAnalyzeCommandForVerifiedDirectory() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("f040-\(UUID().uuidString)")
        let child = root.appendingPathComponent("My Project's Docs")
        try fm.createDirectory(at: child, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let fixture = try makeFixture(root: root, child: child)
        let report = try #require(fixture.presentation.report)
        let page = fixture.makePage(report: report)

        page.copyCommand(child.path, report: report)
        let expected = try #require(DiskReadOnlyCommand.analyzeCommand(for: child.path))
        #expect(fixture.sender.commands == [expected])
        #expect(fixture.revealed.isEmpty)
    }

    @Test func copyCommandRejectsMovedOrOutsideTargetWithoutWritingSender() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("f040-\(UUID().uuidString)")
        let child = root.appendingPathComponent("child")
        try fm.createDirectory(at: child, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let fixture = try makeFixture(root: root, child: child)
        let report = try #require(fixture.presentation.report)
        let page = fixture.makePage(report: report)

        // 不存在/已移动路径：revealURL 复核失败，不生成命令、不写发送方。
        page.copyCommand(root.appendingPathComponent("gone").path, report: report)
        #expect(fixture.sender.commands.isEmpty)

        // 根之外的路径同样不在本次扫描范围内。
        page.copyCommand("/etc/hosts", report: report)
        #expect(fixture.sender.commands.isEmpty)
    }

    @Test func copyCommandRejectsListedDirectorySwappedToFile() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("f040-\(UUID().uuidString)")
        let child = root.appendingPathComponent("child")
        let swapped = root.appendingPathComponent("swap")
        try fm.createDirectory(at: child, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: swapped)
        defer { try? fm.removeItem(at: root) }

        let data = try JSONSerialization.data(withJSONObject: [
            "path": root.path, "scan_status": "complete", "total_size": 1,
            "entries": [
                ["name": "child", "path": child.path, "scan_status": "complete", "size": 1, "is_dir": true, "modified_at": "2026-12-15T00:00:00Z"],
                ["name": "swap", "path": swapped.path, "scan_status": "complete", "size": 1, "is_dir": true]
            ]
        ])
        let report = try JSONDecoder().decode(DiskReport.self, from: data)
        let fixture = Fixture(report: report, root: root)
        let page = fixture.makePage(report: report)

        // 报告原列目录，磁盘上已被换成文件：不生成命令、不写发送方。
        page.copyCommand(swapped.path, report: report)
        #expect(fixture.sender.commands.isEmpty)
    }

    @Test func previewPageDoesNotCopyAndJumpCallbackIsWiredSeparately() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("f040-\(UUID().uuidString)")
        let child = root.appendingPathComponent("child")
        try fm.createDirectory(at: child, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let data = try reportData(root: root, child: child)
        let report = try JSONDecoder().decode(DiskReport.self, from: data)
        let sender = RecordingCommandSender()
        var jumped = false
        let page = DashboardDiskPage(
            preview: true, busy: false, report: report, directory: child,
            onChooseDirectory: {}, onRefresh: {}, onStop: {},
            onPick: { _ in }, onReveal: { _, _ in },
            showLargeFiles: .constant(false),
            currentReportRevision: { nil },
            rootDirectory: root,
            onOpenCleanReview: { jumped = true },
            commandSender: sender
        )

        // 预览/无有效代次：复制动作不落发送方。
        page.copyCommand(child.path, report: report)
        #expect(sender.commands.isEmpty)

        // 跳转闭包由生产装配传入；离屏直接调用只验证接线可达，不激活窗口。
        page.onOpenCleanReview?()
        #expect(jumped == true)
    }

    // MARK: - Fixture

    private func reportData(root: URL, child: URL) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "path": root.path, "scan_status": "complete", "total_size": 1,
            "entries": [[
                "name": child.lastPathComponent, "path": child.path,
                "scan_status": "complete", "size": 1, "is_dir": true,
                "modified_at": "2026-12-15T00:00:00Z"
            ]]
        ])
    }

    @MainActor
    private final class Fixture {
        var presentation: DiskReportPresentation
        let root: URL
        let sender = RecordingCommandSender()
        private(set) var choices: [String] = []
        private(set) var revealed: [String] = []

        init(report: DiskReport, root: URL) {
            presentation = DiskReportPresentation(report: report)
            self.root = root
        }

        func makePage(report: DiskReport) -> DashboardDiskPage {
            DashboardDiskPage(
                preview: false, busy: false, report: report, directory: root,
                onChooseDirectory: {}, onRefresh: {}, onStop: {},
                onPick: { self.choices.append($0.path) },
                onReveal: { path, _ in self.revealed.append(path) },
                showLargeFiles: .constant(false),
                currentReportRevision: { self.presentation.reportRevision },
                rootDirectory: root,
                onOpenCleanReview: {},
                commandSender: sender
            )
        }
    }

    private func makeFixture(root: URL, child: URL) throws -> Fixture {
        let data = try reportData(root: root, child: child)
        let report = try JSONDecoder().decode(DiskReport.self, from: data)
        return Fixture(report: report, root: root)
    }
}
