import AppKit
import SwiftUI
import Testing
import Vision
@testable import ResourceCore
@testable import ResourceManagement

@MainActor @Suite struct MenuPanelCustomizationF057RenderingTests {
    @Test func panelUsesSavedOptInAndReflowsOnlyTheSelectedSnapshotValues() async throws {
        let suite = "ResourceManagement.F057.Rendering.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let fixture = try JSONDecoder().decode(Snapshot.self, from: Data(#"""
            {"health_score":91,"cpu":{"usage":22.5},"memory":{"used_percent":67.2},
             "disks":[{"mount":"/","device":"/dev/disk1","total":1000,"used":439,"used_percent":43.9}],
             "batteries":[{"percent":87.3}]}
            """#.utf8))

        let standard = try await recognize(fixture, defaults: defaults)
        #expect(standard.position(of: "87.3") == nil)
        #expect(standard.position(of: "22.5") != nil)

        let key = "statusPanel.customization"
        defaults.set(#"{"isEnabled":true,"layout":"row","indicators":["battery","cpu","memory","startupVolume"]}"#, forKey: key)
        let row = try await recognize(fixture, defaults: defaults)
        let rowFirst = try #require(row.position(of: "87.3"), "Opt-in must show the selected battery snapshot reading.")
        let rowSecond = try #require(row.position(of: "22.5"))
        let rowThird = try #require(row.position(of: "67.2"))
        let rowLast = try #require(row.position(of: "43.9"))
        #expect(rowFirst.midX < rowSecond.midX && rowSecond.midX < rowThird.midX && rowThird.midX < rowLast.midX)
        #expect(abs(rowFirst.midY - rowLast.midY) < 0.03)

        defaults.set(#"{"isEnabled":true,"layout":"grid","indicators":["battery","cpu","memory","startupVolume"]}"#, forKey: key)
        let grid = try await recognize(fixture, defaults: defaults)
        let gridFirst = try #require(grid.position(of: "87.3"))
        let gridSecond = try #require(grid.position(of: "22.5"))
        let gridThird = try #require(grid.position(of: "67.2"))
        let gridLast = try #require(grid.position(of: "43.9"))
        #expect(gridFirst.midX < gridSecond.midX && gridThird.midX < gridLast.midX)
        #expect(gridFirst.midY - gridThird.midY > 0.05)
        #expect(abs(gridThird.midY - gridLast.midY) < 0.03)
    }

    private func recognize(_ snapshot: Snapshot, defaults: UserDefaults) async throws -> [VNRecognizedTextObservation] {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        try #require(app.activationPolicy() == .prohibited && !app.isActive)
        let frame = CGRect(x: 0, y: 0, width: 550, height: 680)
        let host = NSHostingView(rootView: AuxiliaryPage(page: .menuPanel, snapshot: snapshot, navigate: { _ in })
            .defaultAppStorage(defaults)
            .environment(\.locale, Locale(identifier: "en_US"))
            .frame(width: frame.width, height: frame.height)
            .background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil }
        host.frame = frame
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(75))
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        try #require(!window.isVisible && !app.isActive)
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["en-US", "zh-Hans"]
        try VNImageRequestHandler(cgImage: try #require(rep.cgImage)).perform([request])
        return request.results ?? []
    }
}

private extension [VNRecognizedTextObservation] {
    func position(of substring: String) -> CGRect? {
        for observation in self {
            if let text = observation.topCandidates(1).first,
               let range = text.string.range(of: substring)
                ?? text.string.range(of: substring.replacingOccurrences(of: ".", with: ",")),
               let box = try? text.boundingBox(for: range) {
                return box.boundingBox
            }
        }
        return nil
    }
}
