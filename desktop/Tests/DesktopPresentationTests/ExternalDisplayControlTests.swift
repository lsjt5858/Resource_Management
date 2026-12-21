import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceManagement

@MainActor private final class MockExternalDisplayBackend: ExternalDisplayControlBackend {
    var trusted = false
    var promptCount = 0
    var startResult = true
    var startCalls = 0
    var stopCalls = 0
    var displayList = [ExternalDisplayInfo(id: 1, name: "外接显示器 1", isBuiltin: false)]
    var pointerID: UInt32? = 1
    var brightness: Double? = 0.5
    var setBrightnessResult = true
    var brightnessCalls: [(UInt32, Double)] = []
    var volume: Double? = 0.4
    var setVolumeResult = true
    var volumeCalls: [Double] = []
    var toggleMuteResult = true
    var muteCalls = 0

    func accessibilityTrusted() -> Bool { trusted }
    func requestAccessibilityPrompt() { promptCount += 1 }
    func startIntercepting(handler: @escaping (ExternalDisplayKey) -> Bool) -> Bool {
        startCalls += 1
        return startResult
    }
    func stopIntercepting() { stopCalls += 1 }
    func displays() -> [ExternalDisplayInfo] { displayList }
    func pointerDisplayID() -> UInt32? { pointerID }
    func currentBrightness(displayID: UInt32) -> Double? { brightness }
    func setBrightness(_ value: Double, displayID: UInt32) -> Bool {
        brightnessCalls.append((displayID, value))
        if setBrightnessResult { brightness = value }
        return setBrightnessResult
    }
    func currentVolume() -> Double? { volume }
    func setVolume(_ value: Double) -> Bool {
        volumeCalls.append(value)
        if setVolumeResult { volume = value }
        return setVolumeResult
    }
    func toggleMute() -> Bool {
        muteCalls += 1
        return toggleMuteResult
    }
}

@MainActor @Suite struct ExternalDisplayControlTests {
    private func defaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "ResourceManagement.ExternalDisplay.\(UUID())"))
    }

    @Test func externalDisplayControlDefaultsOffRequiresAccessibilityAndPersists() throws {
        let backend = MockExternalDisplayBackend()
        let defaults = try defaults()
        let controller = ExternalDisplayControlController(backend: backend, defaults: defaults)
        #expect(!controller.isEnabled)
        #expect(controller.enable() == false)
        #expect(backend.promptCount == 1)
        #expect(backend.startCalls == 0)
        #expect(controller.lastError?.contains("辅助功能") == true)

        backend.trusted = true
        #expect(controller.enable() == true)
        #expect(controller.isEnabled)
        #expect(backend.startCalls == 1)
        #expect(defaults.bool(forKey: "externalDisplayControl.enabled"))

        controller.disable()
        #expect(!controller.isEnabled)
        #expect(backend.stopCalls == 1)
        #expect(!defaults.bool(forKey: "externalDisplayControl.enabled"))
    }

    @Test func externalDisplayControlAdjustsBrightnessVolumeAndMuteByPointerDisplay() throws {
        let backend = MockExternalDisplayBackend()
        backend.trusted = true
        let controller = ExternalDisplayControlController(backend: backend, defaults: try defaults())
        #expect(controller.enable())
        #expect(!controller.handleKey(.brightnessUp) || backend.brightnessCalls.count == 1)
        #expect(backend.brightnessCalls.count == 1)
        #expect(backend.brightnessCalls.first?.0 == 1)
        #expect(abs((backend.brightnessCalls.first?.1 ?? 0) - 0.5625) < 0.0001)
        #expect(controller.notice?.contains("亮度") == true)

        #expect(controller.handleKey(.brightnessDown))
        #expect(abs((backend.brightness ?? 0) - 0.5) < 0.0001)
        #expect(controller.handleKey(.volumeUp))
        #expect(abs((backend.volumeCalls.first ?? 0) - 0.4625) < 0.0001)
        #expect(controller.handleKey(.mute))
        #expect(backend.muteCalls == 1)

        backend.pointerID = nil
        #expect(!controller.handleKey(.volumeDown))
        #expect(controller.notice?.contains("没有可用显示器") == true)
        backend.pointerID = 1
        backend.brightness = nil
        #expect(!controller.handleKey(.brightnessUp))
        #expect(controller.notice?.contains("不支持硬件亮度") == true)
        backend.brightness = 0.5
        backend.setVolumeResult = false
        #expect(!controller.handleKey(.volumeUp))
        #expect(controller.lastError?.contains("音量") == true)
        controller.disable()
        #expect(!controller.handleKey(.mute))
    }

    @Test func externalDisplayBackendUsesFixedHelperProtocol() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("external-display-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = root.appendingPathComponent("mole-hardware-helper")
        try Data("#!/bin/sh\n".utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)

        var commands: [[String]] = []
        let backend = ProcessExternalDisplayControlBackend(
            helperPath: helper,
            runner: { _, arguments in
                commands.append(arguments)
                switch arguments.first {
                case "display-brightness-get": return (0, "0.5\n", "")
                case "display-volume-get": return (0, "0.4\n", "")
                default: return (0, "", "")
                }
            }
        )
        #expect(backend.currentBrightness(displayID: 7) == 0.5)
        #expect(backend.setBrightness(0.6, displayID: 7))
        #expect(backend.currentVolume() == 0.4)
        #expect(backend.setVolume(0.5))
        #expect(backend.toggleMute())
        #expect(commands.map { $0.first } == [
            "display-brightness-get",
            "display-brightness-set",
            "display-volume-get",
            "display-volume-set",
            "display-mute-toggle"
        ])

        let missing = ProcessExternalDisplayControlBackend(
            helperPath: root.appendingPathComponent("missing"),
            runner: { _, _ in
                Issue.record("missing helper must not run")
                return (0, "", "")
            }
        )
        #expect(missing.currentBrightness(displayID: 1) == nil)
        #expect(!missing.setBrightness(0.5, displayID: 1))
        #expect(!missing.toggleMute())
    }

    @Test func externalDisplayControlPreviewRendersOffscreenWithoutInstallingTap() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let view = ExternalDisplayControlToolView(preview: true)
        let host = NSHostingView(rootView: view
            .environment(\.colorScheme, .dark)
            .frame(width: 640, height: 260)
            .background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 260),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        #expect(!window.isVisible && !app.isActive)
    }
}
