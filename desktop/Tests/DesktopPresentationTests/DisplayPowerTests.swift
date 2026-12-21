import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceManagement

@MainActor private final class MockDisplayPowerBackend: DisplayPowerBackend {
    var displayList: [DisplayPowerDisplay] = []
    var onStates: [UInt32: Bool] = [:]
    var setResults: [UInt32: Bool] = [:]
    var calls: [(UInt32, Bool)] = []

    func displays() -> [DisplayPowerDisplay] { displayList }
    func isOn(displayID: UInt32) -> Bool { onStates[displayID] ?? true }
    func setOn(_ on: Bool, displayID: UInt32) -> Bool {
        calls.append((displayID, on))
        let result = setResults[displayID] ?? true
        if result { onStates[displayID] = on }
        return result
    }
}

@MainActor @Suite struct DisplayPowerTests {
    private func makeBackend() -> MockDisplayPowerBackend {
        let backend = MockDisplayPowerBackend()
        backend.displayList = [
            DisplayPowerDisplay(id: 1, name: "内建显示器", isBuiltin: true, isMain: true),
            DisplayPowerDisplay(id: 2, name: "外接显示器 1", isBuiltin: false, isMain: false)
        ]
        backend.onStates = [1: true, 2: true]
        return backend
    }

    @Test func displayPowerTurnsOffOneAndKeepsAtLeastOneOn() {
        let backend = makeBackend()
        let controller = DisplayPowerController(backend: backend)
        controller.refresh()
        #expect(controller.displays.count == 2)
        #expect(controller.states[2] == true)

        #expect(controller.setPower(displayID: 2, on: false) == .completed)
        #expect(controller.states[2] == false)
        #expect(backend.calls.last?.0 == 2)
        #expect(backend.calls.last?.1 == false)

        let last = controller.setPower(displayID: 1, on: false)
        #expect(last.title.contains("至少保留一个"))
        #expect(controller.states[1] == true)
        #expect(backend.calls.count == 1)

        let unknown = controller.setPower(displayID: 99, on: false)
        #expect(unknown.title.contains("未知"))
    }

    @Test func displayPowerRestoresAllAndReportsCaptureFailure() {
        let backend = makeBackend()
        let controller = DisplayPowerController(backend: backend)
        controller.refresh()
        _ = controller.setPower(displayID: 2, on: false)
        #expect(controller.setPower(displayID: 2, on: true) == .completed)
        #expect(controller.states[2] == true)

        backend.setResults[2] = false
        let failed = controller.setPower(displayID: 2, on: false)
        #expect(failed.title.contains("失败"))
        #expect(controller.states[2] == true)

        backend.setResults[2] = true
        _ = controller.setPower(displayID: 2, on: false)
        controller.restoreAll()
        #expect(controller.states[2] == true)
        #expect(controller.lastMessage?.contains("全部") == true)
    }

    @Test func displayPowerPreviewRendersOffscreenWithoutCapturingDisplays() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let view = DisplayPowerToolView(preview: true)
        let host = NSHostingView(rootView: view
            .environment(\.colorScheme, .dark)
            .frame(width: 640, height: 280)
            .background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 280),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        #expect(!window.isVisible && !app.isActive)
    }
}
