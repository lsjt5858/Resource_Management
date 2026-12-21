import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceManagement

@MainActor private final class MockPeriodicMaintenanceBackend: PeriodicMaintenanceBackend {
    var isAvailable = true
    var outcome: PeriodicMaintenanceOutcome = .completed("已完成")
    var calls: [[PeriodicMaintenanceScope]] = []

    func run(scopes: [PeriodicMaintenanceScope]) -> PeriodicMaintenanceOutcome {
        calls.append(scopes)
        return outcome
    }
}

@MainActor @Suite struct PeriodicMaintenanceTests {
    @Test func periodicMaintenanceSkipsUnavailableUnconfirmedAndEmptyScopes() {
        let backend = MockPeriodicMaintenanceBackend()
        backend.isAvailable = false
        let controller = PeriodicMaintenanceController(backend: backend)
        controller.refresh()
        #expect(!controller.isAvailable)

        let unconfirmed = controller.run(scopes: [.daily], confirmed: false)
        #expect(unconfirmed.title.contains("确认"))
        #expect(backend.calls.isEmpty)

        let empty = controller.run(scopes: [], confirmed: true)
        #expect(empty.title.contains("跳过"))
        #expect(backend.calls.isEmpty)

        let unavailable = controller.run(scopes: [.daily, .weekly], confirmed: true)
        #expect(unavailable.title.contains("跳过"))
        #expect(backend.calls.isEmpty)
    }

    @Test func periodicMaintenanceRunsSelectedScopesAndReportsFailure() {
        let backend = MockPeriodicMaintenanceBackend()
        let controller = PeriodicMaintenanceController(backend: backend)
        controller.refresh()
        #expect(controller.isAvailable)

        let completed = controller.run(scopes: [.daily, .weekly], confirmed: true)
        #expect(completed == .completed("已完成"))
        #expect(backend.calls == [[.daily, .weekly]])
        #expect(controller.lastMessage?.contains("已完成") == true)

        backend.outcome = .failed("系统例行维护失败，可能已取消管理员授权。")
        let failed = controller.run(scopes: [.monthly], confirmed: true)
        #expect(failed.title.contains("失败"))
        #expect(controller.lastMessage?.contains("失败") == true)
    }

    @Test func periodicMaintenanceBackendUsesFixedPeriodicCommand() {
        var commands: [(String, [String])] = []
        let backend = ProcessPeriodicMaintenanceBackend(
            available: true,
            runner: { executable, arguments in
                commands.append((executable, arguments))
                return (0, "")
            }
        )
        #expect(backend.isAvailable)
        #expect(backend.run(scopes: [.daily, .weekly]) == .completed("已执行 每日、每周 系统例行维护"))
        #expect(commands.count == 1)
        #expect(commands.first?.0 == "/usr/bin/osascript")
        #expect(commands.first?.1.first == "-e")
        #expect(commands.first?.1.last?.contains("/usr/sbin/periodic daily weekly") == true)
        #expect(commands.first?.1.last?.contains("with administrator privileges") == true)

        var unavailableCommands = 0
        let unavailable = ProcessPeriodicMaintenanceBackend(
            available: false,
            runner: { _, _ in
                unavailableCommands += 1
                return (0, "")
            }
        )
        #expect(unavailable.run(scopes: [.daily]).title.contains("跳过"))
        #expect(unavailableCommands == 0)

        let failing = ProcessPeriodicMaintenanceBackend(
            available: true,
            runner: { _, _ in (1, "denied") }
        )
        #expect(failing.run(scopes: [.monthly]).title.contains("失败"))
    }

    @Test func periodicMaintenancePreviewRendersOffscreenWithoutRunningCommand() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let view = PeriodicMaintenanceView(preview: true)
        let host = NSHostingView(rootView: view
            .environment(\.colorScheme, .dark)
            .frame(width: 640, height: 240)
            .background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 240),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        #expect(!window.isVisible && !app.isActive)
    }
}
