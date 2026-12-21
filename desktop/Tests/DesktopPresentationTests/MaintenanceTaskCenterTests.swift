import AppKit
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor
private final class MockMemoryPressureBackend: MemoryPressureBackend {
    var free: Int?
    var purgeResult: (status: Int32, stderr: String)?
    var purgeCalls = 0

    func freePercentage() -> Int? { free }

    func purge() -> (status: Int32, stderr: String)? {
        purgeCalls += 1
        return purgeResult
    }
}

@MainActor
@Suite struct MaintenanceTaskCenterTests {
    @Test func memoryCleanupSkipsNormalPressureAndRunsPurgeWhenLow() {
        let backend = MockMemoryPressureBackend()
        let controller = MemoryCleanupController(backend: backend)

        backend.free = 77
        let normal = controller.run()
        guard case .notNeeded(let normalReason) = normal else {
            Issue.record("内存压力正常应返回不需要")
            return
        }
        #expect(normalReason.contains("77%"))
        #expect(backend.purgeCalls == 0)
        #expect(controller.lastOutcome == normal)

        backend.free = 5
        backend.purgeResult = (0, "")
        #expect(controller.run() == .completed)
        #expect(backend.purgeCalls == 1)

        backend.purgeResult = (1, "denied")
        let failed = controller.run()
        guard case .failed(let reason) = failed else {
            Issue.record("purge 失败应返回失败")
            return
        }
        #expect(reason.contains("管理员权限"))
        #expect(backend.purgeCalls == 2)

        backend.free = nil
        guard case .failed(let reason) = controller.run() else {
            Issue.record("无法读取压力应返回失败")
            return
        }
        #expect(reason.contains("无法读取内存压力"))
        #expect(backend.purgeCalls == 2)

        #expect(ProcessMemoryPressureBackend.parseFreePercentage(
            "The system has 34359738368\nSystem-wide memory free percentage: 77%\nPageouts: 19536"
        ) == 77)
        #expect(ProcessMemoryPressureBackend.parseFreePercentage("no data") == nil)
        #expect(ProcessMemoryPressureBackend.parseFreePercentage("free percentage: 101%") == nil)
    }

    @Test func maintenanceTaskCenterRunsSpecsAndBuildsGroupedReport() {
        var runCount = 0
        let specs: [MaintenanceTaskSpec] = [
            MaintenanceTaskSpec(id: "quicklook", title: "重建快速查看缓存", group: .quickLookMemory) {
                runCount += 1
                return (.completed, nil)
            },
            MaintenanceTaskSpec(id: "memory", title: "释放闲置物理内存", group: .quickLookMemory) {
                return (.notNeeded, "内存压力正常（空闲 77%），未执行释放。")
            },
            MaintenanceTaskSpec(id: "search", title: "刷新 Spotlight 界面", group: .search) {
                return (.skipped, "相关进程未运行，无需刷新")
            },
            MaintenanceTaskSpec(id: "database", title: "检查数据库可压缩空间", group: .database) {
                return (.notNeeded, "未发现可压缩数据库。")
            },
            MaintenanceTaskSpec(id: "system", title: "刷新通知中心界面", group: .systemMaintenance) {
                return (.failed, "刷新 NotificationCenter 失败，请稍后重试。")
            }
        ]
        let controller = MaintenanceTaskCenterController(specs: specs)
        #expect(controller.report == nil)
        controller.runAll()
        let report = controller.report
        #expect(report?.results.count == 5)
        #expect(report?.groups.map(\.group) == MaintenanceReport.Group.allCases)
        #expect(report?.totals.completed == 1)
        #expect(report?.totals.skipped == 1)
        #expect(report?.totals.notNeeded == 2)
        #expect(report?.totals.failed == 1)
        #expect(report?.results(in: .quickLookMemory).map(\.title) == ["重建快速查看缓存", "释放闲置物理内存"])
        #expect(report?.results(in: .systemMaintenance).first?.outcome == .failed)
        #expect(runCount == 1)
        #expect(!controller.isRunning)
        #expect(controller.lastMessage == nil)

        controller.runAll()
        #expect(runCount == 2)
        #expect(controller.report?.results.count == 5)
    }

    @Test func maintenanceTaskCenterPreviewRendersOffscreenWithoutRunningTasks() {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let host = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 960, height: 900),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        host.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: MaintenanceTaskCenterView(preview: true))
        root.frame = CGRect(x: 0, y: 0, width: 960, height: 900)
        host.contentView = root
        root.layoutSubtreeIfNeeded()
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
    }
}
