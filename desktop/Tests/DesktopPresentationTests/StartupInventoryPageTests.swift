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
        #expect(initial.sampleBundle == nil)

        let result = StartupInventoryPage(preview: true, scenario: .result)
        #expect(result.sample?.complete == true)
        #expect(result.sample?.items.count == 3)
        #expect(result.sample?.items.allSatisfy { $0.running == .unverified } == true)
        let bundle = result.sampleBundle
        #expect(bundle?.complete == true)
        #expect(bundle?.helpers.count == 2)
        #expect(bundle?.helpers.allSatisfy { $0.registration == .unverified && $0.running == .unverified } == true)
        #expect(bundle?.helpers.allSatisfy { $0.relativePath.hasPrefix("Contents/Library/") } == true)

        let empty = StartupInventoryPage(preview: true, scenario: .empty)
        #expect(empty.sample?.complete == true)
        #expect(empty.sample?.items.isEmpty == true)
        #expect(empty.sampleBundle == nil)

        let failure = StartupInventoryPage(preview: true, scenario: .failure)
        #expect(failure.sample?.complete == false)
        #expect(failure.sample?.sourceIssues.count == 2)
        #expect(failure.sampleBundle == nil)
    }

    @MainActor @Test func productionPageHasNoBundleResultUntilSelection() {
        let model = BundleScanModel()
        let page = StartupInventoryPage(preview: false, scanModel: model)
        #expect(page.sampleBundle == nil)
        #expect(model.bundle == nil)
        #expect(!model.busy)
    }

    @MainActor @Test func productionSelectionScansFixtureBundleAndKeepsResult() async throws {
        let app = try makeFixtureApp(bundleID: "dev.example.page.demo", label: "dev.example.page.demo.agent")
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        let model = BundleScanModel()
        let page = StartupInventoryPage(preview: false, scanModel: model)

        let task = page.selectBundle(app)
        await task.value

        #expect(!model.busy)
        #expect(model.bundle?.complete == true)
        #expect(model.bundle?.appBundleID == "dev.example.page.demo")
        #expect(model.bundle?.helpers.count == 1)
        #expect(model.bundle?.helpers.allSatisfy { $0.registration == .unverified && $0.running == .unverified } == true)
    }

    @MainActor @Test func swappingBundleDoesNotWriteStaleResult() async throws {
        let appA = try makeFixtureApp(bundleID: "dev.example.a", label: "dev.example.a.agent")
        let appB = try makeFixtureApp(bundleID: "dev.example.b", label: "dev.example.b.agent")
        defer {
            try? FileManager.default.removeItem(at: appA.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: appB.deletingLastPathComponent())
        }
        let model = BundleScanModel()
        let page = StartupInventoryPage(preview: false, scanModel: model)

        let taskA = page.selectBundle(appA)
        let taskB = page.selectBundle(appB)
        await taskB.value
        await taskA.value

        #expect(model.bundle?.appBundleID == "dev.example.b")
        #expect(model.bundle?.helpers.first?.label == "dev.example.b.agent")
    }

    @MainActor @Test func cancelledBundleSelectionDropsPendingResult() async throws {
        let app = try makeFixtureApp(bundleID: "dev.example.c", label: "dev.example.c.agent")
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        let model = BundleScanModel()
        let page = StartupInventoryPage(preview: false, scanModel: model)

        let task = page.selectBundle(app)
        page.cancelBundle()
        await task.value

        #expect(model.bundle == nil)
        #expect(!model.busy)
    }

    @MainActor @Test func nonAppSelectionReportsIncompleteWithoutCrash() async throws {
        let loose = FileManager.default.temporaryDirectory
            .appendingPathComponent("startup-page-loose-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: loose, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: loose) }
        let model = BundleScanModel()
        let page = StartupInventoryPage(preview: false, scanModel: model)

        let task = page.selectBundle(loose)
        await task.value

        #expect(model.bundle?.complete == false)
        #expect(!(model.bundle?.issues.isEmpty ?? true))
    }

    private func makeFixtureApp(bundleID: String, label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("startup-page-bundle-\(UUID())", isDirectory: true)
        let app = dir.appendingPathComponent("Demo.app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try writeFixturePlist(["CFBundleIdentifier": bundleID],
                               at: contents.appendingPathComponent("Info.plist"))
        let agents = contents.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        try writeFixturePlist(["Label": label],
                              at: agents.appendingPathComponent("demo.agent.plist"))
        return app
    }

    private func writeFixturePlist(_ dict: [String: String], at url: URL) throws {
        var body = ""
        for (key, value) in dict {
            body += "<key>\(key)</key><string>\(value)</string>"
        }
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>\(body)</dict></plist>
        """
        try Data(xml.utf8).write(to: url)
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
