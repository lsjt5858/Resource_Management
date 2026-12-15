import AppKit
import Foundation
import SwiftUI
import Vision
import Testing
@testable import ResourceCore
@testable import ResourceManagement

// F047 · 磁盘读写速率展示判据。与网络汇总同一口径：速率 0 或缺读数显示「未知」，
// 不表述为空闲；只有正有限读数才格式化速率。速率行取自独立的 disk_io 段，
// 不依赖是否采集到卷列表。

private func diskIO(_ json: String) throws -> Snapshot.DiskIO? {
    let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
    return snapshot.diskIO
}

@MainActor private func mountedPageText(_ json: String) async throws -> String {
    let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
    let app = NSApplication.shared
    _ = app.setActivationPolicy(.prohibited)
    let defaults = try #require(UserDefaults(suiteName: "disk.f047.\(UUID())"))
    let page = StatusDashboardPage(preview: true, busy: false, snapshot: snapshot,
                                   onRefresh: {}, onStop: {})
    let frame = CGRect(x: 0, y: 0, width: 900, height: 1100)
    let host = NSHostingView(rootView: page
        .environment(\.locale, Locale(identifier: "en_US"))
        .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
        .environment(\.colorScheme, .dark)
        .defaultAppStorage(defaults)
        .frame(width: frame.width, height: frame.height)
        .background(Color(nsColor: .windowBackgroundColor)))
    let window = NSWindow(contentRect: frame, styleMask: [.borderless],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = host
    host.frame = frame
    defer { window.contentView = nil }
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(75))
    window.displayIfNeeded()
    host.layoutSubtreeIfNeeded()
    let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: rep)
    let image = try #require(rep.cgImage)
    let request = VNRecognizeTextRequest()
    request.recognitionLanguages = ["zh-Hans", "en-US"]
    try VNImageRequestHandler(cgImage: image).perform([request])
    return (request.results ?? [])
        .sorted { $0.boundingBox.midY > $1.boundingBox.midY }
        .compactMap { $0.topCandidates(1).first?.string.filter { !$0.isWhitespace } }
        .joined(separator: "\n")
}

@Test func positiveRatesFormatAsMiBPerSecond() throws {
    let rates = DiskIORates(diskIO: try diskIO(#"{"disk_io":{"read_rate":2.5,"write_rate":1.25}}"#))
    #expect(rates.hasReading == true)
    #expect(rates.readText == "2.5 MiB/s")
    #expect(rates.writeText == "1.25 MiB/s")
}

@Test func zeroRatesAreUnknownNotIdle() throws {
    let rates = DiskIORates(diskIO: try diskIO(#"{"disk_io":{"read_rate":0,"write_rate":0}}"#))
    #expect(rates.hasReading == false)
    #expect(rates.readText == "未知")
    #expect(rates.writeText == "未知")
}

@Test func missingSegmentStaysUnknown() throws {
    let rates = DiskIORates(diskIO: try diskIO(#"{"disks":[]}"#))
    #expect(rates.hasReading == false)
    #expect(rates.readText == "未知")
    #expect(rates.writeText == "未知")
}

@Test func oneSideUnknownDoesNotHideTheOther() throws {
    let rates = DiskIORates(diskIO: try diskIO(#"{"disk_io":{"read_rate":0.5,"write_rate":0}}"#))
    #expect(rates.hasReading == true)
    #expect(rates.readText == "512 KiB/s")
    #expect(rates.writeText == "未知")
}

@MainActor @Test func rateRowRendersWithoutAnyVolumeRow() async throws {
    // No `disks` array at all; the aggregate rate row must still render from
    // the independent disk_io segment. OCR strips whitespace, so compare the
    // space-normalized text.
    let text = try await mountedPageText(#"{"disk_io":{"read_rate":2.5,"write_rate":1.25}}"#)
    let normalized = text.filter { !$0.isWhitespace }
    #expect(normalized.contains("2.5MiB/s"))
    #expect(normalized.contains("1.25MiB/s"))
}
