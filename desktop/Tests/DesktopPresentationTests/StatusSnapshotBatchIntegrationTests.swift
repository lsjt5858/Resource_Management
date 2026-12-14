import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

/// Opt-in: use only the specified test-owned directory containing bin/status-go.
/// No inventory, notification, picker, screen capture or real preference change.
@MainActor @Test func realStatusBackendFeedsMemoryAndAlertPageWithoutPublishingHostData() async throws {
    guard let root = ProcessInfo.processInfo.environment["MOLE_BATCH_STATUS_ROOT"] else { return }
    let cli = ReadOnlyCLI(root: URL(fileURLWithPath: root))
    let first = try await cli.status()
    let snapshot: Snapshot
    if first.memory?.compression_status == "unavailable" {
        // The bounded kernel probe may time out under concurrent builds. Its
        // failure must be explicit and not erase the rest of the snapshot.
        #expect(first.memory?.compressed_bytes == nil && (first.memory?.total ?? 0) > 0)
        snapshot = try await cli.status()
    } else { snapshot = first }
    let memory = try #require(snapshot.memory)
    #expect((memory.total ?? 0) > 0)
    #expect(memory.compression_status == "ok" && memory.compressed_bytes != nil)
    #expect(memory.wired_bytes != nil && memory.app_estimate_bytes != nil)
    let breakdown = MemoryBreakdownF046(memory: memory)
    #expect(!breakdown.wiredText.contains("未核实") && !breakdown.appText.contains("未核实"))
    #expect(["normal", "warn", "critical"].contains(memory.pressure ?? ""))
    #expect(memory.swap_available == true && memory.swap_used != nil && memory.swap_total != nil)
    let app = NSApplication.shared
    _ = app.setActivationPolicy(.prohibited)
    let defaults = try #require(UserDefaults(suiteName: "status.batch.\(UUID())"))
    let page = StatusDashboardPage(preview: false, busy: false, snapshot: snapshot,
                                   onRefresh: {}, onStop: {}, previewHealthExpanded: false)
    let frame = CGRect(x: 0, y: 0, width: 900, height: 650)
    let host = NSHostingView(rootView: page.defaultAppStorage(defaults).frame(width: frame.width, height: frame.height))
    let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.contentView = nil }
    host.layoutSubtreeIfNeeded(); window.displayIfNeeded()
    #expect(!window.isVisible && !app.isActive && host.fittingSize.width >= 900)
}
