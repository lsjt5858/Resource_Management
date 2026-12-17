import AppKit
import SwiftUI
#if !MOLE_MEMORY_CHECK
import Testing
#endif
@testable import ResourceCore
@testable import ResourceManagement

// F184 · 清单状态区分：未加载 / 读取中 / 读取失败 / 已加载；真空清单、全坏清单、
// 筛选无匹配三分。离屏渲染，不激活应用、不读取宿主目录。

@MainActor private func makePage(
    apps: [InstalledApp]?,
    droppedRows: Int = 0,
    partialRows: Int = 0,
    loadFailed: Bool = false,
    busy: Bool = false,
    query: String = "",
    cancelled: Bool = false
) -> AppsDashboardPage {
    AppsDashboardPage(
        active: .apps,
        preview: false,
        scenario: .initial,
        apps: apps,
        droppedRows: droppedRows,
        partialRows: partialRows,
        loadFailed: loadFailed,
        busy: busy,
        onRefresh: {},
        navigate: { _ in },
        search: .constant(query),
        source: .constant("全部来源"),
        reverse: .constant(false),
        ordering: .constant(.name),
        cancelled: cancelled
    )
}

private func sampleApps() -> [InstalledApp] {
    let json = #"""
    [
      {"name": "Alpha", "bundle_id": "test.a", "source": "App", "uninstall_name": "alpha", "path": "/fixture/a.app", "size": "1 KB"},
      {"name": "Beta", "bundle_id": "test.b", "source": "Homebrew", "uninstall_name": "beta", "path": "/fixture/b.app", "size": "N/A"}
    ]
    """#
    return (try? JSONDecoder().decode([InstalledApp].self, from: Data(json.utf8))) ?? []
}

@MainActor func checkAppInventoryPresentation() throws {
    enum Failure: Error { case classification }
    let apps = sampleApps()
    let fresh = makePage(apps: apps, droppedRows: 1, partialRows: 1)
    let stale = makePage(apps: apps, loadFailed: true)
    let invalid = makePage(apps: [], droppedRows: 2)
    guard apps.count == 2, makePage(apps: nil).listState == .notLoaded,
          makePage(apps: nil, busy: true).listState == .loading,
          makePage(apps: nil, loadFailed: true).listState == .failed,
          !makePage(apps: nil, loadFailed: true).showsInstalledCount,
          stale.loadFailed, stale.emptyKind == .rows, stale.listState == .loaded,
          fresh.droppedRows == 1, fresh.partialRows == 1, fresh.emptyKind == .rows,
          makePage(apps: []).emptyKind == .genuinelyEmpty,
          invalid.emptyKind == .allRowsDropped, !invalid.showsInstalledCount,
          makePage(apps: apps, query: "never-matches").emptyKind == .noMatch else { throw Failure.classification }
}

#if !MOLE_MEMORY_CHECK
@Suite struct AppsDashboardPageF184Tests {

    @MainActor @Test func nilWithoutBusyOrFailureIsNotLoaded() {
        let page = makePage(apps: nil)
        #expect(page.listState == .notLoaded)
    }

    @MainActor @Test func nilWhileBusyIsLoading() {
        let page = makePage(apps: nil, busy: true)
        #expect(page.listState == .loading)
    }

    @MainActor @Test func nilWithFailureIsFailureState() {
        let page = makePage(apps: nil, loadFailed: true)
        #expect(page.listState == .failed)
    }

    @MainActor @Test func retainedOldListAfterFailureStaysLoaded() {
        let page = makePage(apps: sampleApps(), loadFailed: true)
        #expect(page.listState == .loaded)
        #expect(page.emptyKind == .rows)
    }

    @MainActor @Test func emptyListWithNoDroppedRowsIsGenuinelyEmpty() {
        let page = makePage(apps: [], droppedRows: 0)
        #expect(page.listState == .loaded)
        #expect(page.emptyKind == .genuinelyEmpty)
    }

    @MainActor @Test func emptyListWithDroppedRowsIsAllRowsDropped() {
        let page = makePage(apps: [], droppedRows: 3)
        #expect(page.listState == .loaded)
        #expect(page.emptyKind == .allRowsDropped)
        #expect(page.showsInstalledCount == false)
    }

    @MainActor @Test func nonemptyListFilteredOutIsNoMatch() {
        let page = makePage(apps: sampleApps(), query: "not-found")
        #expect(page.listState == .loaded)
        #expect(page.emptyKind == .noMatch)
    }

    @MainActor @Test func countOnlyShownWithCredibleList() {
        #expect(makePage(apps: nil).showsInstalledCount == false)
        #expect(makePage(apps: nil, busy: true).showsInstalledCount == false)
        #expect(makePage(apps: nil, loadFailed: true).showsInstalledCount == false)
        #expect(makePage(apps: sampleApps()).showsInstalledCount == true)
    }

    @MainActor @Test func partialRowsAreSurfacedToView() {
        let page = makePage(apps: sampleApps(), partialRows: 2)
        #expect(page.partialRows == 2)
    }

    @MainActor @Test func uninstallStatusRendersMarsOffscreenOnlyWhileWaitingForAList() async throws {
        let app = NSApplication.shared
        _ = app.setActivationPolicy(.prohibited)
        let cases: [(String, AppsDashboardPage, AppsDashboardPage.ListState)] = [
            ("uninstall-idle", makePage(apps: nil), .notLoaded),
            ("uninstall-loading", makePage(apps: nil, busy: true), .loading),
            ("uninstall-cancelled", makePage(apps: nil, cancelled: true), .cancelled),
            ("uninstall-failed", makePage(apps: nil, loadFailed: true), .failed),
            ("uninstall-list-retained", makePage(apps: sampleApps(), cancelled: true), .loaded)
        ]
        for (name, page, state) in cases {
            #expect(page.listState == state)
            let frame = CGRect(x: 0, y: 0, width: 1200, height: 690)
            let host = NSHostingView(rootView: page.frame(width: frame.width, height: frame.height)
                .background(DashboardTheme.background(.apps))
                .environment(\.colorScheme, .dark))
            let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host; host.frame = frame
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
            window.displayIfNeeded()
            let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            let centerX = image.pixelsWide / 2, centerY = image.pixelsHigh * 4 / 10
            let scale = max(1, image.pixelsWide / 1200)
            let colors = try [-60, -30, 0, 30, 60].map { offset in
                try #require(image.colorAt(x: centerX + offset * scale, y: centerY)?.usingColorSpace(.deviceRGB))
            }
            #expect(colors.contains { $0.redComponent > 0.4 && $0.redComponent - $0.blueComponent > 0.15 } == (state != .loaded))
            if let output = ProcessInfo.processInfo.environment["RESOURCE_PLANET_RENDER_DIR"] {
                let png = try #require(image.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: output).appendingPathComponent(name + ".png"))
            }
            #expect(!window.isVisible && !app.isActive)
        }
    }

    @MainActor @Test func offscreenRenderDoesNotActivateOrReadHost() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        try #require(app.activationPolicy() == .prohibited && !app.isActive)

        let cases: [[InstalledApp]?] = [nil, sampleApps(), []]
        for apps in cases {
            let page = makePage(apps: apps, droppedRows: apps?.isEmpty == true ? 2 : 0, loadFailed: apps == nil)
            let host = NSHostingView(rootView: page.frame(width: 900, height: 600))
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 900, height: 600),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
            #expect(!window.isVisible && !NSApp.isActive)
            window.contentView = nil
        }
    }
}
#endif
