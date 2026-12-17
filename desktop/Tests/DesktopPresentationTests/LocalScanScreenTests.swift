import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

private final class ProgressTape: @unchecked Sendable {
    private let lock = NSLock(); private var values: [AIDataInventory.Progress] = []
    func append(_ value: AIDataInventory.Progress) { lock.withLock { values.append(value) } }
    var snapshot: [AIDataInventory.Progress] { lock.withLock { values } }
}

@MainActor @Test func localScanProgressAndReviewScreensUseMeasuredFixtureData() async throws {
    let fm = FileManager.default, home = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("scan-review-\(UUID())")
    let tape = ProgressTape(); defer { try? fm.removeItem(at: home) }
    let names = ["Library/Caches/Google/Chrome", "Library/Caches/Yarn", "Library/Logs/DiagnosticReports", ".codex/sessions"]
    for (i,n) in names.enumerated() {
        let dir = home.appendingPathComponent(n); try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(repeating: 1, count: (i+1)*1024).write(to: dir.appendingPathComponent("PRIVATE-NAME"))
    }
    let rows = try await AIDataInventory.scan(home, scope: .mac, onProgress: tape.append)
    let progress = tape.snapshot
    #expect(progress.first?.logicalBytes == 0 && progress.last?.logicalBytes == 6144)
    #expect(progress.last?.ordinal == progress.last?.total && progress.allSatisfy { !$0.path.contains("PRIVATE-NAME") })
    #expect(zip(progress, progress.dropFirst()).allSatisfy { $0.logicalBytes <= $1.logicalBytes && $0.ordinal <= $1.ordinal })
    #expect(Set(rows.map(LocalScanGroup.group)) == [.app, .dev, .system]); #expect(LocalScanGroup.recommended(rows) == [names[0]])
    let ai = try await AIDataInventory.scan(home, scope: .ai); let session = try #require(ai.first); #expect(ai.count == 1 && !LocalScanGroup.eligible(session))
    let partial = try AIDataInventory.scan(home, entryLimit: 0, scope: .mac); #expect(!partial.isEmpty && partial.allSatisfy { !LocalScanGroup.eligible($0) }); #expect(LocalScanGroup.size(partial) == "大小未核实")
    let step = try #require(progress.first(where: { $0.logicalBytes > 0 }))
    let pages: [(String, AnyView)] = [("activity", AnyView(LocalScanActivityView(mode: .mac, progress: step, cancel: {}))), ("review", AnyView(LocalScanReviewPage(items: rows, mode: .mac, close: {}, rescan: {}, canRescan: true, pathAction: { _,_ in "" })))]
    var images: [Data] = []
    for (name, page) in pages {
        let canvas = page.frame(width: 1200, height: 700).background(DashboardTheme.background(.clean)).environment(\.colorScheme, .dark)
        let app = NSApplication.shared; _ = app.setActivationPolicy(.prohibited)
        let host = NSHostingView(rootView: canvas), frame = CGRect(x: 0, y: 0, width: 1200, height: 700)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; host.frame = frame
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(100)); window.displayIfNeeded(); host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds)); host.cacheDisplay(in: host.bounds, to: rep)
        #expect(!window.isVisible && rep.pixelsWide >= 1200); #expect(LocalScanActivityView.earth != nil)
        let png = try #require(rep.representation(using: .png, properties: [:])); images.append(png)
        if let output = ProcessInfo.processInfo.environment["RESOURCE_SCAN_SCREEN_RENDER_DIR"] { try png.write(to: URL(fileURLWithPath: output).appendingPathComponent(name + ".png")) }
    }
    #expect(images[0] != images[1]); #expect(try Data(contentsOf: home.appendingPathComponent(names[0]+"/PRIVATE-NAME")) == Data(repeating: 1, count: 1024))
}
