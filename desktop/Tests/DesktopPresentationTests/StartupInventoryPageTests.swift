import AppKit
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

// F028 · 页面契约。预览只使用内置确定性样例；离屏渲染不激活应用、不读取宿主目录。

@Suite struct StartupInventoryPageTests {
    @MainActor @Test func previewScenariosMapToDeterministicSamples() {
        let initial = StartupInventoryPage(preview: true, scenario: .initial)
        #expect(initial.sample == nil)

        let result = StartupInventoryPage(preview: true, scenario: .result)
        #expect(result.sample?.complete == true)
        #expect(result.sample?.items.count == 3)
        #expect(result.sample?.items.allSatisfy { $0.running == .unverified } == true)

        let empty = StartupInventoryPage(preview: true, scenario: .empty)
        #expect(empty.sample?.complete == true)
        #expect(empty.sample?.items.isEmpty == true)

        let failure = StartupInventoryPage(preview: true, scenario: .failure)
        #expect(failure.sample?.complete == false)
        #expect(failure.sample?.sourceIssues.count == 2)
    }

    @MainActor @Test func pagesRenderOffscreenWithoutActivatingOrHostRead() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        try #require(app.activationPolicy() == .prohibited && !app.isActive)

        for scenario in SoftwarePreviewScenario.allCases {
            let page = StartupInventoryPage(preview: true, scenario: scenario)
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
