import AppKit
import ResourceCore
import SwiftUI
import Testing
@testable import ResourceManagement

@MainActor
private final class MockPrivacyUsageDetector: PrivacyUsageDetecting {
    var snapshot = PrivacyUsageSnapshot()
    var detectCount = 0

    func detect() -> PrivacyUsageSnapshot {
        detectCount += 1
        return snapshot
    }
}

@MainActor
@Suite struct PrivacyAlertControllerTests {
    private func makeDefaults() -> (suite: String, defaults: UserDefaults) {
        let suite = "ResourceManagement.F069.Controller.\(UUID())"
        return (suite, UserDefaults(suiteName: suite)!)
    }

    @Test func privacyMicrophoneAlertDeduplicatesAndRespectsMuteRestore() {
        let (suite, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let detector = MockPrivacyUsageDetector()
        let controller = PrivacyAlertController(
            detector: detector, defaults: defaults, pollInterval: 1.0
        )
        let meeting = PrivacyActiveApp(bundleID: "com.example.meeting", name: "示例会议", pid: 42)

        controller.startMonitoring()
        #expect(controller.isMonitoring)
        #expect(detector.detectCount == 1)
        #expect(controller.snapshot.microphoneApps.isEmpty)
        #expect(controller.recentAlerts.isEmpty)

        detector.snapshot.microphoneApps = [meeting]
        controller.poll()
        #expect(controller.recentAlerts.count == 1)
        #expect(controller.recentAlerts.first?.kind == .microphone)
        #expect(controller.recentAlerts.first?.appName == "示例会议")
        #expect(controller.recentAlerts.first?.bundleID == "com.example.meeting")

        controller.poll()
        #expect(controller.recentAlerts.count == 1)

        #expect(controller.mute(bundleID: meeting.bundleID, device: .microphone))
        #expect(controller.isMuted(bundleID: meeting.bundleID, device: .microphone))
        controller.clearAlerts()
        detector.snapshot.microphoneApps = []
        controller.poll()
        detector.snapshot.microphoneApps = [meeting]
        controller.poll()
        #expect(controller.recentAlerts.isEmpty)

        #expect(controller.restore(bundleID: meeting.bundleID, device: .microphone))
        detector.snapshot.microphoneApps = []
        controller.poll()
        detector.snapshot.microphoneApps = [meeting]
        controller.poll()
        #expect(controller.recentAlerts.count == 1)

        controller.stopMonitoring()
        #expect(!controller.isMonitoring)
    }

    @Test func privacyCameraAlertFiresOnUsageEdgesOnlyWhenKnown() {
        let (suite, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let detector = MockPrivacyUsageDetector()
        let controller = PrivacyAlertController(
            detector: detector, defaults: defaults, pollInterval: 1.0
        )
        detector.snapshot.cameraInUse = false
        detector.snapshot.cameraKnown = true

        controller.startMonitoring()
        #expect(controller.recentAlerts.isEmpty)

        detector.snapshot.cameraInUse = true
        controller.poll()
        #expect(controller.recentAlerts.count == 1)
        #expect(controller.recentAlerts.first?.kind == .camera)

        controller.poll()
        #expect(controller.recentAlerts.count == 1)

        detector.snapshot.cameraInUse = false
        controller.poll()
        detector.snapshot.cameraInUse = true
        controller.poll()
        #expect(controller.recentAlerts.count == 2)

        detector.snapshot.cameraKnown = false
        detector.snapshot.cameraInUse = false
        controller.poll()
        detector.snapshot.cameraInUse = true
        controller.poll()
        #expect(controller.recentAlerts.count == 2)
        controller.stopMonitoring()
    }

    @Test func privacyPreferencesPersistAndRejectInvalidBundleIDs() {
        let (suite, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let detector = MockPrivacyUsageDetector()
        let controller = PrivacyAlertController(detector: detector, defaults: defaults)
        #expect(controller.mute(bundleID: "", device: .microphone) == false)
        #expect(controller.mute(bundleID: "unknown", device: .microphone) == false)
        #expect(controller.mute(bundleID: "com.example/recorder", device: .microphone) == false)
        #expect(controller.mute(bundleID: "com.example.recorder", device: .microphone))
        #expect(controller.mutedBundleIDs(for: .microphone) == ["com.example.recorder"])

        let reloaded = PrivacyAlertController(detector: detector, defaults: defaults)
        #expect(reloaded.isMuted(bundleID: "com.example.recorder", device: .microphone))
        #expect(reloaded.restore(bundleID: "unknown", device: .microphone) == false)
        #expect(reloaded.restore(bundleID: "com.example.recorder", device: .microphone))
        #expect(!reloaded.isMuted(bundleID: "com.example.recorder", device: .microphone))

        #expect(reloaded.mute(bundleID: "com.example.a", device: .microphone))
        #expect(reloaded.mute(bundleID: "com.example.b", device: .microphone))
        reloaded.restoreAll(device: .microphone)
        #expect(reloaded.mutedBundleIDs(for: .microphone).isEmpty)
    }

    @Test func privacyToolPreviewRendersOffscreenWithoutStartingMonitoring() {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let host = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 1000),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        host.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: PrivacyAlertToolView(preview: true))
        root.frame = CGRect(x: 0, y: 0, width: 900, height: 1000)
        host.contentView = root
        root.layoutSubtreeIfNeeded()
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
    }
}
