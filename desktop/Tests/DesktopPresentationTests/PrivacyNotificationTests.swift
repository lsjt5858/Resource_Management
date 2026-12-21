import Foundation
import Testing
@testable import ResourceManagement

@MainActor private final class MockPrivacyDetector: PrivacyUsageDetecting {
    var snapshot = PrivacyUsageSnapshot()
    func detect() -> PrivacyUsageSnapshot { snapshot }
}

@MainActor private final class MockPrivacyNotificationSink: PrivacyNotificationSink {
    var allowed = true
    var posts: [(PrivacyAlertEvent.Kind, String)] = []
    var requests = 0
    func requestPermission() async -> Bool { requests += 1; return allowed }
    func post(kind: PrivacyAlertEvent.Kind, appName: String) async -> Bool {
        posts.append((kind, appName))
        return true
    }
}

@MainActor @Suite struct PrivacyNotificationTests {
    private func defaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "ResourceManagement.PrivacyNotify.\(UUID())"))
    }

    @Test func privacyNotificationsRequirePermissionAndPersist() async throws {
        let sink = MockPrivacyNotificationSink()
        let d = try defaults()
        let controller = PrivacyAlertController(detector: MockPrivacyDetector(), defaults: d, notificationSink: sink)
        #expect(!controller.systemNotificationsEnabled)
        sink.allowed = false
        #expect(await controller.setSystemNotificationsEnabled(true) == false)
        #expect(!controller.systemNotificationsEnabled)
        #expect(sink.requests == 1)
        sink.allowed = true
        #expect(await controller.setSystemNotificationsEnabled(true))
        #expect(controller.systemNotificationsEnabled)
        let reloaded = PrivacyAlertController(detector: MockPrivacyDetector(), defaults: d, notificationSink: sink)
        #expect(reloaded.systemNotificationsEnabled)
        reloaded.resumeNotificationsIfEnabled()
        reloaded.leaveTool()
        #expect(reloaded.isMonitoring)
        #expect(await reloaded.setSystemNotificationsEnabled(false))
        reloaded.leaveTool()
        #expect(!reloaded.isMonitoring)
        controller.stopMonitoring()
        #expect(!reloaded.systemNotificationsEnabled)
    }

    @Test func privacyNotificationsPostOnNewDeviceUseOnlyWhenEnabled() async throws {
        let detector = MockPrivacyDetector()
        let sink = MockPrivacyNotificationSink()
        let controller = PrivacyAlertController(detector: detector, defaults: try defaults(), notificationSink: sink)
        #expect(await controller.setSystemNotificationsEnabled(true))
        detector.snapshot.microphoneApps = [PrivacyActiveApp(bundleID: "com.example.meeting", name: "示例会议", pid: 42)]
        controller.poll()
        try await Task.sleep(for: .milliseconds(60))
        #expect(sink.posts.count == 1)
        #expect(sink.posts.first?.0 == .microphone)
        #expect(sink.posts.first?.1 == "示例会议")
        #expect(await controller.setSystemNotificationsEnabled(false))
        detector.snapshot.microphoneApps = []
        controller.poll()
        detector.snapshot.microphoneApps = [PrivacyActiveApp(bundleID: "com.example.meeting", name: "示例会议", pid: 42)]
        controller.poll()
        try await Task.sleep(for: .milliseconds(60))
        #expect(sink.posts.count == 1)
    }
}
