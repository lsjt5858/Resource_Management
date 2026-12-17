import AppKit
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor
@Suite struct AIDataOccupancyViewTests {
    /// 无边框离屏挂载；不激活前台，不显示窗口。
    private func mountOffscreen<V: View>(_ view: V) -> (host: NSWindow, root: NSHostingView<V>) {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let host = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 760),
            styleMask: [.borderless], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: view)
        root.frame = CGRect(x: 0, y: 0, width: 900, height: 760)
        host.contentView = root
        root.layoutSubtreeIfNeeded()
        return (host, root)
    }

    @Test func occupancyPreviewShowsDeterministicSamplesWithoutReadingHost() {
        let view = AIDataOccupancyView(preview: true)
        let report = view.shownReport
        #expect(report == AIDataOccupancyView.sampleReport)
        let statuses = report?.targets.map(\.status) ?? []
        #expect(statuses.contains { if case .inUse = $0 { return true } else { return false } })
        #expect(statuses.contains { $0 == .notObserved })
        #expect(statuses.contains { if case .unknown = $0 { return true } else { return false } })
        #expect(statuses.contains { $0 == .pathMissing })
        #expect(report?.incomplete.isEmpty == false)
        #expect(report?.checkedAt == Date(timeIntervalSince1970: 1_716_000_000))

        let (host, _) = mountOffscreen(view)
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
        #expect(view.shownReport == AIDataOccupancyView.sampleReport)
    }

    @Test func liveViewStartsEmptyAndDoesNotAutoScan() {
        let view = AIDataOccupancyView(preview: false)
        #expect(view.shownReport == nil)

        let (host, _) = mountOffscreen(view)
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
        #expect(view.shownReport == nil)
    }
}
