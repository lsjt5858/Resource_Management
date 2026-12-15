import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

// Opt-in live check for F045 / F047 / F049. The `MOLE_BATCH_STATUS_ROOT` directory
// must hold a freshly built `bin/status-go`; when it is absent this suite skips
// instead of early-returning. The snapshot stays in memory: no JSON file is
// written, no host path, mount name or process name is logged. The page mounts
// offscreen in a borderless prohibited-policy window; no refresh, no host
// probe, no pick/reveal.
private let liveCheckout = ProcessInfo.processInfo.environment["MOLE_BATCH_STATUS_ROOT"]

@MainActor
@Test(.enabled(if: liveCheckout != nil, "Requires an isolated checkout with a freshly built bin/status-go"))
func statusDashboardLiveF045047049MountsReadOnlySnapshotOffscreen() async throws {
    let root = URL(fileURLWithPath: try #require(liveCheckout))
    let snapshot = try await ReadOnlyCLI(root: root).status()

    // Decode-level contract sanity. A collection failure surfaces as an explicit
    // nil; never a fabricated idle load, free byte figure or positive rate.
    if let cpu = snapshot.cpu {
        for load in [cpu.load1, cpu.load5, cpu.load15] {
            #expect(load == nil || (load!.isFinite && load! >= 0))
        }
        #expect(!(cpu.load1 == 0 && cpu.load5 == 0 && cpu.load15 == 0),
                "An all-zero load triple is indistinguishable from a failed probe and must decode as nil.")
    }
    for disk in snapshot.disks ?? [] {
        let free = disk.total >= disk.used ? disk.total - disk.used : 0
        #expect(disk.purgeable == nil || disk.purgeable! <= free,
                "purgeable bytes must not exceed the remaining free space.")
    }
    if let io = snapshot.diskIO {
        #expect(io.readRateMBs == nil || io.readRateMBs! > 0)
        #expect(io.writeRateMBs == nil || io.writeRateMBs! > 0)
    }
    // The battery list state and power evidence decode independently; the view
    // distinguishes unavailable / empty / retained / allDropped.
    _ = snapshot.batteryEvidence.listState
    _ = snapshot.batteryEvidence.power.direction

    let app = NSApplication.shared
    _ = app.setActivationPolicy(.prohibited)
    let defaults = try #require(UserDefaults(suiteName: "status.live.\(UUID())"))
    let page = StatusDashboardPage(preview: false, busy: false, snapshot: snapshot,
                                    onRefresh: {}, onStop: {}, previewHealthExpanded: false)
    // Narrow frame mirrors the 360pt offscreen layout used by the ranking tests.
    let frame = CGRect(x: 0, y: 0, width: 360, height: 1100)
    let host = NSHostingView(rootView: page.defaultAppStorage(defaults)
        .frame(width: frame.width, height: frame.height))
    let window = NSWindow(contentRect: frame, styleMask: [.borderless],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.contentView = nil }
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()

    #expect(!window.isVisible && !app.isActive)
}
