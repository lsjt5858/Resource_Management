import AppKit
import ResourceCore
import SwiftUI
import Testing
@testable import ResourceManagement

@MainActor @Test func speedRetryCannotReplaceLastSuccessWithACancelledRun() async throws {
    let sample = try JSONDecoder().decode(NetworkMeasurements.Speed.self, from:
        Data(#"{"dl_throughput":130700000,"ul_throughput":14900000}"#.utf8))
    let model = SpeedTestSession()
    #expect(model.phase == .idle && model.last == nil)
    await model.start { _ in sample }?.value
    let timestamp = try #require(model.last?.date)
    var deliver: CheckedContinuation<NetworkMeasurements.Speed, Never>?
    let old = model.start { _ in await withCheckedContinuation { deliver = $0 } }
    let limit = ContinuousClock.now + .seconds(2)
    while deliver == nil && ContinuousClock.now < limit { await Task.yield() }
    let pending = try #require(deliver)
    #expect(model.phase == .running && model.last?.date == timestamp)
    model.cancel()
    #expect(model.phase == .cancelled)
    await model.start { _ in throw URLError(.notConnectedToInternet) }?.value
    pending.resume(returning: sample)
    await old?.value
    #expect(model.phase == .failed && model.last?.date == timestamp)
    #expect(model.last?.speed.down == 130_700_000 && model.last?.speed.latency == nil)
}

@MainActor @Test func speedShowsOnlyCurrentRunSamplesThenFreezesTheFinalReport() async throws {
    func reading(_ json: String) throws -> NetworkMeasurements.Speed {
        try JSONDecoder().decode(NetworkMeasurements.Speed.self, from: Data(json.utf8))
    }
    let previous = try reading(#"{"dl_throughput":8000000,"base_rtt":77}"#)
    let interim = try reading(#"{"dl_throughput":42000000,"ul_throughput":4500000}"#)
    let final = try reading(#"{"dl_throughput":39000000,"ul_throughput":5300000,"base_rtt":26}"#)
    let model = SpeedTestSession()
    await model.start { _ in previous }?.value
    var late: NetworkMeasurements.SampleHandler?
    await model.start { report in
        late = report
        #expect(model.displayedSpeed == nil)
        await report(interim)
        #expect(model.phase == .running && model.displayedSpeed == interim)
        #expect(model.displayedSpeed?.latency == nil && model.last?.speed == previous)
        return final
    }?.value
    #expect(model.phase == .complete && model.displayedSpeed == final)
    await model.start { report in
        await late?(previous)
        #expect(model.displayedSpeed == nil)
        await report(interim)
        model.cancel()
        await report(previous)
        #expect(model.phase == .cancelled && model.displayedSpeed == final)
        return interim
    }?.value
    #expect(model.last?.speed == final)
}

// Explicit opt-in: the ordinary Swift suite never starts a bandwidth test.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["RESOURCE_LIVE_SPEED"] == "1"))
func systemSpeedPublishesBeforeCompletionAndRendersMeasuredValues() async throws {
    let model = SpeedTestSession()
    let start = ProcessInfo.processInfo.systemUptime
    var samples: [(seconds: Double, speed: NetworkMeasurements.Speed)] = []
    let subscription = model.$live.sink { value in
        if let value, model.phase == .running { samples.append((ProcessInfo.processInfo.systemUptime - start, value)) }
    }
    defer { subscription.cancel(); model.cancel() }
    let job = try #require(model.start())
    let deadline = ContinuousClock.now + .seconds(30)
    while model.phase == .running && samples.filter({ ($0.speed.down ?? 0) > 0 && ($0.speed.up ?? 0) > 0 }).count < 2,
          ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
    try #require(model.phase == .running && model.last == nil)
    let mid = try #require(model.displayedSpeed)
    #expect((mid.down ?? 0) > 0 && (mid.up ?? 0) > 0 && mid.latency == nil)
    if let path = ProcessInfo.processInfo.environment["RESOURCE_LIVE_SPEED_PNG"] {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let frame = CGRect(x: 0, y: 0, width: 520, height: 390)
        let host = NSHostingView(rootView: SpeedMeasurementPanel(session: model, preview: false)
            .padding(24).environment(\.locale, Locale(identifier: "zh_CN")).preferredColorScheme(.dark)
            .frame(width: frame.width, height: frame.height).background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        defer { window.contentView = nil }
        host.frame = frame; host.layoutSubtreeIfNeeded(); window.displayIfNeeded()
        try #require(!window.isVisible && model.phase == .running)
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
    }
    await job.value
    let result = try #require(model.last?.speed)
    #expect(model.phase == .complete && model.displayedSpeed == result)
    #expect(samples.count >= 2 && samples.allSatisfy { $0.speed.latency == nil })
    let positive = samples.filter { ($0.speed.down ?? 0) > 0 && ($0.speed.up ?? 0) > 0 }
    for index in Set([0, positive.count / 2, positive.count - 1]).sorted() where positive.indices.contains(index) {
        let point = positive[index]
        print(String(format: "Live %.1fs: ↓ %.2f Mbps ↑ %.2f Mbps", point.seconds,
                     (point.speed.down ?? 0) / 1e6, (point.speed.up ?? 0) / 1e6))
    }
    print("In-flight samples: \(samples.count); final report: \(result)")
}

private actor StoreLookupTape: AppStoreLookupTransport {
    private(set) var calls: [String] = []
    func lookup(bundleID: String, country: String) async throws -> Data {
        calls.append(country + ":" + bundleID)
        return Data(#"{"resultCount":1,"results":[{"bundleId":"dev.example.row","kind":"mac-software","version":"2.0"}]}"#.utf8)
    }
}

@MainActor @Test func installedRowChecksOneBundleAndRestoresWithoutLookingUpAgain() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let app = root.appendingPathComponent("Editor.app"), contents = app.appendingPathComponent("Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let plist = contents.appendingPathComponent("Info.plist")
    func writeVersion(_ version: String) throws {
        let data = try PropertyListSerialization.data(fromPropertyList:
            ["CFBundleIdentifier": "dev.example.row", "CFBundleShortVersionString": version], format: .xml, options: 0)
        try data.write(to: plist)
    }
    try writeVersion("1.0")
    let tape = StoreLookupTape()
    let defaults = try #require(UserDefaults(suiteName: "ResourceManagement.Row.\(UUID())"))
    let model = AppStoreUpdateCheckModel(transport: tape, preferences: .init(defaults: defaults))
    let missing = root.appendingPathComponent("Missing.app").path
    let all = [InstalledApp(name: "Editor", path: app.path, bundleID: .value("dev.example.row")),
               InstalledApp(name: "Other", path: missing)]
    let page = AppStoreUpdatePage(preview: false, scenario: .initial, model: model, apps: all)
    #expect(page.rows(matching: "").map(\.id) == [app.path, missing])
    #expect(page.rows(matching: " ROW ").map(\.id) == [app.path])
    #expect(await tape.calls.isEmpty)
    await model.check(at: app.path)?.value
    #expect(page.rows(matching: "").filter(\.available).map(\.id) == [app.path])
    let checked = try #require(model.checks[app.path])
    let rule = try #require(AppStoreUpdateIgnoreRule(bundleID: "dev.example.row", channel: .macAppStoreCN, remoteVersion: "2.0"))
    model.ignore(checked)
    #expect(page.rows(matching: "editor").first?.rule == rule)
    model.restoreRule(rule)
    #expect(page.rows(matching: "editor").first?.available == true)
    #expect(model.check(at: missing) == nil)
    #expect(page.rows(matching: "Other").first?.outcome == .unavailable(.invalidBundle))
    try writeVersion("3.0")
    model.revalidateChecks()
    #expect(page.rows(matching: "").allSatisfy { !$0.available })
    #expect(await tape.calls == ["cn:dev.example.row"])
}

@MainActor @Test func networkAndUpdateScreensRenderAtWindowSize() async throws {
    let app = NSApplication.shared
    if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
    let dir = ProcessInfo.processInfo.environment["RESOURCE_UPDATE_PREVIEW_DIR"]
    let singleSample = try JSONDecoder().decode(Snapshot.self, from: Data(#"{"collected_at":"2026-01-02T03:04:56Z","network":[{"name":"sample-tunnel"},{"name":"sample-carrier"}],"network_history":{"rx_history":[0.5],"tx_history":[2.5]}}"#.utf8))
    let screens: [(String, DesktopPage, SoftwarePreviewScenario)] = [
        ("network", .network, .initial), ("networkTotals", .network, .initial), ("speed", .speed, .initial),
        ("updates", .updates, .initial), ("updates-result", .updates, .result),
        ("updates-empty", .updates, .empty), ("updates-failure", .updates, .failure),
        ("updatesIgnored", .updates, .result)
    ]
    for (id, page, scenario) in screens {
        let size = CGSize(width: 1000, height: 676)
        let bounds = CGRect(origin: .zero, size: size)
        let defaults = try #require(UserDefaults(suiteName: "ResourceManagement.Render.\(UUID())"))
        let view = Dashboard(exclusionPreferences: CandidateExclusionPreferences(defaults: defaults),
                             initialPage: page, preview: true, softwareScenario: scenario,
                             previewUpdateIgnored: id == "updatesIgnored",
                             previewSnapshot: id == "networkTotals" ? singleSample : nil)
        let host = NSHostingView(rootView: view.defaultAppStorage(defaults)
            .environment(\.locale, Locale(identifier: "zh_CN")).preferredColorScheme(.dark)
            .frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.frame = bounds
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(120))
        window.displayIfNeeded(); host.layoutSubtreeIfNeeded()
        #expect(!window.isVisible && !app.isActive)
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        #expect(bitmap.pixelsWide >= 960 && png.count > 10_000)
        if let dir { try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(id + ".png"), options: .atomic) }
        window.contentView = nil
    }
}
