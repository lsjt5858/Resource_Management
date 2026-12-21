import AppKit
import Foundation
import ResourceCore
import SwiftUI
import Testing
@testable import ResourceManagement

@MainActor @Suite struct ControlSurfaceIntegrationTests {
    @Test func reopeningDeliversPendingPanelToNewWindowExactlyOnce() async {
        let router = DashboardWindowRouter()
        let app = NSApplication.shared
        _ = app.setActivationPolicy(.prohibited)
        var opens = 0, panels = 0
        router.openNew = { opens += 1 }
        router.show(panel: true)
        #expect(opens == 1)
        let host = NSWindow(contentRect: .init(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        let anchor = DashboardWindowBinding.Anchor(); anchor.showPanel = { panels += 1 }; host.contentView = anchor
        router.attach(anchor); router.attach(anchor)
        await Task.yield()
        #expect(panels == 1)
        #expect(!host.isVisible)
    }

    @Test func localizedNavigationActuallyRendersDifferentGlyphsOffscreen() throws {
        func image(_ locale: Locale) throws -> Data {
            let view = InterfaceText("清理").font(.system(size: 24)).foregroundStyle(.black)
                .frame(width: 160, height: 60).background(.white).environment(\.locale, locale)
            let renderer = ImageRenderer(content: view)
            let cg = try #require(renderer.cgImage)
            return try #require(cg.dataProvider?.data) as Data
        }
        #expect(try image(Locale(identifier: "en")) != image(Locale(identifier: "zh-Hans")))
    }
}
