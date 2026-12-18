import AppKit
import ResourceCore
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor
private final class MockKeepAwakeBackend: KeepAwakePowerBackend {
    var created: [(KeepAwakeAssertionKind, String)] = []
    var released: [UInt32] = []
    var nextToken: UInt32 = 100
    var failKinds: Set<KeepAwakeAssertionKind> = []
    var battery: Int? = 80
    var thermalCritical = false

    func createAssertion(kind: KeepAwakeAssertionKind, reason: String) -> UInt32? {
        created.append((kind, reason))
        guard !failKinds.contains(kind) else { return nil }
        nextToken += 1
        return nextToken
    }

    func releaseAssertion(_ token: UInt32) {
        released.append(token)
    }

    func batteryPercent() -> Int? { battery }
    func isThermalCritical() -> Bool { thermalCritical }
}

@MainActor
@Suite struct KeepAwakeControllerTests {
    @Test func keepAwakeControllerAcquiresAndReleasesPowerAssertionsByTarget() {
        let backend = MockKeepAwakeBackend()
        let controller = KeepAwakeController(backend: backend, autoTicking: false)
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        #expect(controller.start(target: .screen, duration: .timed(minutes: 1), now: start))
        #expect(controller.state.isRunning)
        #expect(backend.created.map(\.0) == [.preventIdleDisplaySleep])
        let firstDisplayToken = backend.nextToken
        controller.stop()
        #expect(controller.state.isActive == false)
        #expect(backend.released == [firstDisplayToken])

        #expect(controller.start(target: .task, duration: .continuous, now: start))
        #expect(backend.created.map(\.0) == [.preventIdleDisplaySleep, .preventIdleSystemSleep])
        controller.stop()
        #expect(backend.released.count == 2)

        #expect(controller.start(target: .both, duration: .timed(minutes: 1), now: start))
        #expect(backend.created.suffix(2).map(\.0) == [.preventIdleDisplaySleep, .preventIdleSystemSleep])
        controller.tick(now: start.addingTimeInterval(59))
        #expect(controller.state.isRunning)
        controller.tick(now: start.addingTimeInterval(60))
        #expect(controller.state.isActive == false)
        #expect(backend.released.count == 4)
    }

    @Test func keepAwakeControllerPausesAndResumesAssertionsOnBatteryAndThermal() {
        let backend = MockKeepAwakeBackend()
        backend.battery = 15
        let controller = KeepAwakeController(backend: backend, autoTicking: false)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(controller.start(target: .both, duration: .timed(minutes: 1), now: start))

        controller.tick(now: start.addingTimeInterval(1))
        #expect(controller.state.isPaused)
        #expect(controller.state.pausedReason == .lowBattery(percent: 15))
        #expect(controller.state.isActive)
        #expect(controller.state.isRunning == false)
        #expect(backend.released.count == 2)

        backend.battery = 50
        controller.tick(now: start.addingTimeInterval(2))
        #expect(controller.state.isRunning)
        #expect(controller.state.pausedReason == nil)
        #expect(backend.created.count == 4)
        #expect(backend.released.count == 2)

        backend.thermalCritical = true
        controller.tick(now: start.addingTimeInterval(3))
        #expect(controller.state.pausedReason == .lidOverheat)
        #expect(backend.released.count == 4)

        backend.thermalCritical = false
        controller.tick(now: start.addingTimeInterval(4))
        #expect(controller.state.isRunning)
        #expect(backend.created.count == 6)

        controller.tick(now: start.addingTimeInterval(60))
        #expect(controller.state.isActive == false)
        #expect(backend.released.count == 6)
    }

    @Test func keepAwakeControllerReportsAssertionFailuresWithoutLeavingActiveState() {
        let backend = MockKeepAwakeBackend()
        backend.failKinds = [.preventIdleDisplaySleep]
        let controller = KeepAwakeController(backend: backend, autoTicking: false)
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        #expect(controller.start(target: .both, duration: .continuous, now: start) == false)
        #expect(controller.state.isActive == false)
        #expect(controller.lastError?.contains("断言") == true)
        #expect(backend.created.count == 1)
        #expect(backend.released.isEmpty)

        backend.failKinds = [.preventIdleSystemSleep]
        backend.created.removeAll()
        #expect(controller.start(target: .both, duration: .continuous, now: start) == false)
        #expect(controller.state.isActive == false)
        #expect(backend.created.count == 2)
        #expect(backend.released.count == 1)
    }

    @Test func keepAwakePreviewRendersOffscreenWithoutCreatingRealAssertions() {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let host = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 1000),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        host.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: SystemToolsView(preview: true))
        root.frame = CGRect(x: 0, y: 0, width: 900, height: 1000)
        host.contentView = root
        root.layoutSubtreeIfNeeded()
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
    }
}
