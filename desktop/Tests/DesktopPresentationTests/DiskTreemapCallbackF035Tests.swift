import Foundation
import ResourceCore
import SwiftUI
import Testing
@testable import ResourceManagement

@MainActor
@Suite struct DiskTreemapCallbackF035Tests {
    @Test func replacingReportAtSameRootRejectsOldActionEvenWithIdenticalEntries() throws {
        try withDirectory { root, child in
            let data = try reportData(root: root, child: child)
            let fixture = try CallbackFixture(report: JSONDecoder().decode(DiskReport.self, from: data))
            let oldAction = try fixture.makeAction()

            // A distinct scan can return exactly the same paths and metadata.
            fixture.presentation.report = try JSONDecoder().decode(DiskReport.self, from: data)
            let newAction = try fixture.makeAction()

            oldAction()
            #expect(fixture.choices.isEmpty)
            newAction()
            #expect(fixture.choices == [child.path])
        }
    }

    @Test func cancellingOrSupersedingScanRejectsOldActionsWhileRetainingReport() throws {
        try withDirectory { root, child in
            let data = try reportData(root: root, child: child)
            let fixture = try CallbackFixture(report: JSONDecoder().decode(DiskReport.self, from: data))
            let beforeRefresh = try fixture.makeAction()

            fixture.presentation.invalidateReportActions() // Starting a refresh retains the displayed report.
            let duringRefresh = try fixture.makeAction()
            beforeRefresh()
            #expect(fixture.choices.isEmpty)

            fixture.presentation.invalidateReportActions() // Cancelling that refresh also retains the report.
            duringRefresh()
            #expect(fixture.choices.isEmpty)

            let afterCancel = try fixture.makeAction()
            afterCancel()
            #expect(fixture.choices == [child.path])
        }
    }

    @Test func leavingDiskPageRejectsAnActionBeforeTheRefreshHandlerRuns() throws {
        try withDirectory { root, child in
            let data = try reportData(root: root, child: child)
            let fixture = try CallbackFixture(report: JSONDecoder().decode(DiskReport.self, from: data))
            let queuedAction = try fixture.makeAction()

            fixture.diskPageIsVisible = false
            queuedAction()
            try fixture.makeAction()()

            #expect(fixture.choices.isEmpty)
        }
    }

    @Test func supersededReportCannotOpenARowGoBackOrRevealInFinder() throws {
        try withDirectory { root, child in
            let data = try reportData(root: root, child: child)
            let fixture = try CallbackFixture(report: JSONDecoder().decode(DiskReport.self, from: data))
            let oldActions = try fixture.makeDirectoryActions(child: child, parent: root)
            fixture.presentation.report = try JSONDecoder().decode(DiskReport.self, from: data)
            let newActions = try fixture.makeDirectoryActions(child: child, parent: root)

            oldActions.forEach { $0() }
            #expect(fixture.choices.isEmpty)
            #expect(fixture.revealed.isEmpty)
            newActions.forEach { $0() }
            #expect(fixture.choices == [child.path, root.path])
            #expect(fixture.revealed == [child.path])

            fixture.diskPageIsVisible = false
            newActions.forEach { $0() }
            #expect(fixture.choices == [child.path, root.path])
            #expect(fixture.revealed == [child.path])
        }
    }

    private func withDirectory(_ test: (URL, URL) throws -> Void) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let child = root.appendingPathComponent("child")
        try fm.createDirectory(at: child, withIntermediateDirectories: false)
        try test(root, child)
    }

    private func reportData(root: URL, child: URL) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "path": root.path, "scan_status": "complete", "total_size": 1,
            "entries": [[
                "name": child.lastPathComponent, "path": child.path,
                "scan_status": "complete", "size": 1, "is_dir": true,
                "modified_at": "2026-12-11T00:00:00Z"
            ]]
        ])
    }

    @MainActor
    private final class CallbackFixture {
        var presentation: DiskReportPresentation
        var diskPageIsVisible = true
        private(set) var choices: [String] = []
        private(set) var revealed: [String] = []

        init(report: DiskReport) { presentation = DiskReportPresentation(report: report) }

        func makeAction() throws -> () -> Void {
            let renderedReport = try #require(presentation.report)
            let tile = try #require(DiskTreemap(entries: renderedReport.entries ?? []).tiles.first)
            let page = makePage(report: renderedReport)
            return { page.treemapPick(tile, report: renderedReport) }
        }

        func makeDirectoryActions(child: URL, parent: URL) throws -> [() -> Void] {
            let renderedReport = try #require(presentation.report)
            let page = makePage(report: renderedReport)
            return [page.directoryAction(child), page.directoryAction(parent), page.revealAction(child.path, report: renderedReport)]
        }

        private func makePage(report: DiskReport) -> DashboardDiskPage {
            DashboardDiskPage(
                preview: false, busy: false, report: report, directory: nil,
                onChooseDirectory: {}, onRefresh: {}, onStop: {},
                onPick: { self.choices.append($0.path) }, onReveal: { path, _ in self.revealed.append(path) },
                showLargeFiles: .constant(false),
                currentReportRevision: { self.diskPageIsVisible ? self.presentation.reportRevision : nil }
            )
        }
    }
}
