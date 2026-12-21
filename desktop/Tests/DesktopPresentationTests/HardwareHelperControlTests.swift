import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor private final class MockHardwareBackend: HardwareHelperBackend {
    var fanAvail: FanControlState.Availability = .available
    var temperature: Double?
    var fanSetResult: FanControlState.Availability?
    var batteryAvail: BatteryChargeLimitState.Availability = .available
    var batterySetResult: BatteryChargeLimitState.Availability?
    var fanCalls: [FanControlState.Mode] = []
    var batteryCalls: [(BatteryChargeLimitState.Mode, Int)] = []

    func fanAvailability() -> FanControlState.Availability { fanAvail }
    func currentTemperature() -> Double? { temperature }
    func setFanMode(_ mode: FanControlState.Mode) -> FanControlState.Availability? {
        fanCalls.append(mode)
        return fanSetResult
    }
    func batteryAvailability() -> BatteryChargeLimitState.Availability { batteryAvail }
    func setBatteryMode(
        _ mode: BatteryChargeLimitState.Mode,
        limitPercent: Int
    ) -> BatteryChargeLimitState.Availability? {
        batteryCalls.append((mode, limitPercent))
        return batterySetResult
    }
}

@MainActor @Suite struct HardwareHelperControlTests {
    @Test func fanControlRejectsNonAutoWhenHelperUnavailable() {
        let backend = MockHardwareBackend()
        backend.fanAvail = .helperNotInstalled
        let controller = FanControlController(backend: backend)
        controller.refresh()
        #expect(controller.state.availability == .helperNotInstalled)
        #expect(controller.state.mode == .systemAuto)
        let rejected = controller.setMode(.cooling)
        #expect(rejected == .rejected(.helperNotInstalled))
        #expect(backend.fanCalls.isEmpty)
        #expect(controller.setMode(.systemAuto) == .unchanged)
    }

    @Test func fanControlAppliesModesAutoRestoresAndReturnsToSystem() {
        let backend = MockHardwareBackend()
        backend.temperature = 55
        let controller = FanControlController(backend: backend)
        controller.refresh()
        #expect(controller.state.availability == .available)
        #expect(controller.setMode(.cooling) == .applied(.cooling))
        #expect(controller.state.mode == .cooling)
        #expect(controller.sampleTemperature(55))
        #expect(controller.state.mode == .systemAuto)
        #expect(backend.fanCalls == [.cooling, .systemAuto])
        #expect(!controller.returnToSystem())
        #expect(controller.setMode(.maxCooling) == .applied(.maxCooling))
        #expect(controller.returnToSystem())
        #expect(controller.state.mode == .systemAuto)
        #expect(backend.fanCalls.last == .systemAuto)

        backend.fanSetResult = .insufficientControl
        let failed = controller.setMode(.cooling)
        #expect(failed == .rejected(.insufficientControl))
        #expect(controller.lastMessage?.contains("控制权") == true)
    }

    @Test func batteryLimitEnablesTemporaryFullRestoresAndRejectsUnavailable() {
        let backend = MockHardwareBackend()
        backend.batteryAvail = .helperNotInstalled
        let unavailable = BatteryChargeLimitController(backend: backend)
        unavailable.refresh()
        #expect(unavailable.enableLimit() == .rejected(.availability(.helperNotInstalled)))
        #expect(backend.batteryCalls.isEmpty)

        backend.batteryAvail = .available
        let controller = BatteryChargeLimitController(backend: backend)
        controller.refresh()
        #expect(controller.startTemporaryFullCharge() == .rejected(.limitNotEnabled))
        #expect(backend.batteryCalls.isEmpty)
        #expect(controller.enableLimit() == .applied(.limitEnabled))
        #expect(controller.state.mode == .limitEnabled)
        #expect(controller.startTemporaryFullCharge() == .applied(.temporaryFullCharge))
        #expect(controller.completeTemporaryFullCharge() == .applied(.limitEnabled))
        #expect(controller.state.mode == .limitEnabled)
        #expect(controller.restoreSystemDefault())
        #expect(controller.state.mode == .systemDefault)
        #expect(backend.batteryCalls.map { $0.0 } == [.limitEnabled, .temporaryFullCharge, .limitEnabled, .systemDefault])
        #expect(backend.batteryCalls.allSatisfy { $0.1 == 80 })
    }

    @Test func hardwareHelperBackendUsesFixedProtocolAndMissingHelperIsNotApplicable() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("hardware-helper-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = root.appendingPathComponent("mole-hardware-helper")
        try Data("#!/bin/sh\n".utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)

        var commands: [(String, [String])] = []
        let backend = ProcessHardwareHelperBackend(
            helperPath: helper,
            runner: { executable, arguments in
                commands.append((executable, arguments))
                switch arguments.first {
                case "fan-availability", "battery-availability": return (0, "available\n", "")
                case "fan-temperature": return (0, "55\n", "")
                default: return (0, "", "")
                }
            }
        )
        #expect(backend.fanAvailability() == .available)
        #expect(backend.currentTemperature() == 55)
        #expect(backend.setFanMode(.cooling) == nil)
        #expect(backend.batteryAvailability() == .available)
        #expect(backend.setBatteryMode(.temporaryFullCharge, limitPercent: 80) == nil)
        #expect(commands.map { $0.1 } == [
            ["fan-availability"],
            ["fan-temperature"],
            ["fan-set", "cooling"],
            ["battery-availability"],
            ["battery-set", "temporaryFullCharge", "80"]
        ])
        #expect(commands.allSatisfy { $0.0 == helper.path })

        let missing = ProcessHardwareHelperBackend(
            helperPath: root.appendingPathComponent("missing"),
            runner: { _, _ in
                Issue.record("missing helper must not run")
                return (0, "", "")
            }
        )
        #expect(missing.fanAvailability() == .helperNotInstalled)
        #expect(missing.batteryAvailability() == .helperNotInstalled)
        #expect(missing.setFanMode(.cooling) == .helperNotInstalled)
        #expect(missing.setBatteryMode(.limitEnabled, limitPercent: 80) == .helperNotInstalled)
    }

    @Test func hardwareHelperPreviewsRenderOffscreenWithoutCallingHelper() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let fan = FanControlToolView(preview: true)
        let battery = BatteryChargeLimitToolView(preview: true)
        let host = NSHostingView(rootView: VStack {
            fan
            battery
        }
        .environment(\.colorScheme, .dark)
        .frame(width: 640, height: 360)
        .background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 360),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        #expect(!window.isVisible && !app.isActive)
    }
}
