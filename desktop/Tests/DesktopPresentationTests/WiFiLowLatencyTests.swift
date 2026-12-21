import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceManagement

@MainActor private final class MockWiFiLowLatencyBackend: WiFiLowLatencyBackend {
    var state: Bool? = false
    var outcome: WiFiLowLatencyOutcome = .completed
    var calls: [Bool] = []

    func currentState() -> Bool? { state }

    func setEnabled(_ enabled: Bool) -> WiFiLowLatencyOutcome {
        calls.append(enabled)
        return outcome
    }
}

@MainActor @Suite struct WiFiLowLatencyTests {
    @Test func wifiLowLatencyRequiresConfirmationAndUpdatesState() {
        let backend = MockWiFiLowLatencyBackend()
        let controller = WiFiLowLatencyController(backend: backend)
        controller.refresh()
        #expect(controller.isKnown && !controller.isEnabled)

        let unconfirmed = controller.setEnabled(true, confirmed: false)
        #expect(unconfirmed.title.contains("确认"))
        #expect(backend.calls.isEmpty)

        #expect(controller.setEnabled(true, confirmed: true) == .completed)
        #expect(backend.calls == [true])
        #expect(controller.isEnabled)

        #expect(controller.setEnabled(false, confirmed: true) == .completed)
        #expect(backend.calls == [true, false])
        #expect(!controller.isEnabled)

        backend.outcome = .failed("无法切换 Wi-Fi 低延迟模式，可能已取消管理员授权或系统不支持 awdl0。")
        let failed = controller.setEnabled(true, confirmed: true)
        #expect(failed.title.contains("失败"))
        #expect(controller.lastMessage?.contains("失败") == true)
    }

    @Test func wifiLowLatencyBackendUsesFixedIfconfigCommand() {
        var commands: [(String, [String])] = []
        let backend = ProcessWiFiLowLatencyBackend(
            runner: { executable, arguments in
                commands.append((executable, arguments))
                return (0, "")
            },
            stateReader: { true }
        )
        #expect(backend.currentState() == true)
        #expect(backend.setEnabled(false) == .completed)
        #expect(commands.count == 1)
        #expect(commands.first?.0 == "/usr/bin/osascript")
        #expect(commands.first?.1.first == "-e")
        #expect(commands.first?.1.last?.contains("/sbin/ifconfig awdl0 down") == true)
        #expect(commands.first?.1.last?.contains("with administrator privileges") == true)

        let failing = ProcessWiFiLowLatencyBackend(
            runner: { _, _ in (1, "denied") },
            stateReader: { nil }
        )
        #expect(failing.currentState() == nil)
        let failed = failing.setEnabled(true)
        #expect(failed.title.contains("失败"))
    }

    @Test func wifiLowLatencyPreviewRendersOffscreenWithoutTouchingSystem() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let view = WiFiLowLatencyToolView(preview: true)
        let host = NSHostingView(rootView: view
            .environment(\.colorScheme, .dark)
            .frame(width: 620, height: 220)
            .background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 620, height: 220),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        #expect(!window.isVisible && !app.isActive)
    }
}
