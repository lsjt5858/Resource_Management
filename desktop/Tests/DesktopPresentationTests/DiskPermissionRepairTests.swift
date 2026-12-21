import AppKit
import Darwin
import Foundation
import SwiftUI
import Testing
@testable import ResourceManagement

@MainActor private final class MockDiskPermissionBackend: DiskPermissionRepairBackend {
    var status: DiskPermissionStatus = .needsRepair
    var outcome: DiskPermissionRepairOutcome = .completed
    var repairCalls = 0

    func check() -> DiskPermissionStatus { status }

    func repair() -> DiskPermissionRepairOutcome {
        repairCalls += 1
        return outcome
    }
}

@MainActor @Suite struct DiskPermissionRepairTests {
    @Test func diskPermissionSkipsNormalAndBlocksUnknownOrUnconfirmed() {
        let backend = MockDiskPermissionBackend()
        let controller = DiskPermissionRepairController(backend: backend)
        controller.refresh()
        #expect(controller.status == .needsRepair)

        let unconfirmed = controller.repair(confirmed: false)
        #expect(unconfirmed.title.contains("确认"))
        #expect(backend.repairCalls == 0)

        backend.status = .normal
        controller.refresh()
        let skipped = controller.repair(confirmed: true)
        #expect(skipped.title.contains("跳过"))
        #expect(backend.repairCalls == 0)

        backend.status = .unknown("无法读取主目录属性")
        controller.refresh()
        let unknown = controller.repair(confirmed: true)
        #expect(unknown.title.contains("失败"))
        #expect(backend.repairCalls == 0)
    }

    @Test func diskPermissionRunsRepairOnlyWhenNeededAndReportsFailure() {
        let backend = MockDiskPermissionBackend()
        let controller = DiskPermissionRepairController(backend: backend)
        controller.refresh()
        let completed = controller.repair(confirmed: true)
        #expect(completed == .completed)
        #expect(backend.repairCalls == 1)
        #expect(controller.lastMessage?.contains("已完成") == true)

        backend.outcome = .failed("修复磁盘读写权限失败，可能已取消管理员授权。")
        let failed = controller.repair(confirmed: true)
        #expect(failed.title.contains("失败"))
        #expect(backend.repairCalls == 2)
    }

    @Test func diskPermissionBackendUsesFixedDiskutilCommand() {
        var commands: [(String, [String])] = []
        let backend = ProcessDiskPermissionRepairBackend(
            checker: { .needsRepair },
            runner: { executable, arguments in
                commands.append((executable, arguments))
                return (0, "")
            }
        )
        #expect(backend.check() == .needsRepair)
        #expect(backend.repair() == .completed)
        #expect(commands.count == 1)
        #expect(commands.first?.0 == "/usr/bin/osascript")
        #expect(commands.first?.1.first == "-e")
        #expect(commands.first?.1.last?.contains("/usr/sbin/diskutil resetUserPermissions / \(getuid())") == true)
        #expect(commands.first?.1.last?.contains("with administrator privileges") == true)

        let failing = ProcessDiskPermissionRepairBackend(
            checker: { .needsRepair },
            runner: { _, _ in (1, "denied") }
        )
        #expect(failing.repair().title.contains("失败"))
    }

    @Test func diskPermissionPreviewRendersOffscreenWithoutRunningRepair() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let view = DiskPermissionRepairView(preview: true)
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
