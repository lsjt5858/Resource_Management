import AppKit
import SwiftUI
import Testing
@testable import ResourceManagement

@MainActor
private final class MockCommonRepairBackend: CommonRepairBackend {
    var outcomes: [CommonRepairController.RepairAction: CommonRepairController.Outcome] = [:]
    var calls: [CommonRepairController.RepairAction] = []

    func refreshInputMethod() -> CommonRepairController.Outcome {
        calls.append(.inputMethod)
        return outcomes[.inputMethod] ?? .completed
    }

    func refreshNotificationCenter() -> CommonRepairController.Outcome {
        calls.append(.notificationCenter)
        return outcomes[.notificationCenter] ?? .completed
    }

    func refreshSpotlight() -> CommonRepairController.Outcome {
        calls.append(.spotlight)
        return outcomes[.spotlight] ?? .skipped("相关进程未运行，无需刷新")
    }

    func clearClipboard() -> CommonRepairController.Outcome {
        calls.append(.clipboard)
        return outcomes[.clipboard] ?? .failed("无法清空系统剪贴板。")
    }
}

@MainActor
@Suite struct CommonRepairControllerTests {
    @Test func commonRepairRunsEachActionAndStoresOutcome() {
        let backend = MockCommonRepairBackend()
        backend.outcomes = [
            .inputMethod: .completed,
            .notificationCenter: .failed("刷新 NotificationCenter 失败，请稍后重试。"),
            .spotlight: .skipped("相关进程未运行，无需刷新"),
            .clipboard: .completed
        ]
        let controller = CommonRepairController(backend: backend)

        #expect(controller.run(.inputMethod) == .completed)
        #expect(controller.run(.notificationCenter) == .failed("刷新 NotificationCenter 失败，请稍后重试。"))
        #expect(controller.run(.spotlight) == .skipped("相关进程未运行，无需刷新"))
        #expect(controller.run(.clipboard) == .completed)
        #expect(backend.calls == [.inputMethod, .notificationCenter, .spotlight, .clipboard])
        #expect(controller.outcome(for: .inputMethod) == .completed)
        #expect(controller.outcome(for: .notificationCenter)?.title.contains("失败") == true)
        #expect(controller.outcome(for: .spotlight)?.title.contains("跳过") == true)
        #expect(controller.outcome(for: .clipboard)?.title == "已完成")

        // 再次执行覆盖旧结果，reset 清空。
        backend.outcomes[.notificationCenter] = .completed
        #expect(controller.run(.notificationCenter) == .completed)
        #expect(controller.outcome(for: .notificationCenter) == .completed)
        controller.reset()
        #expect(controller.outcomes.isEmpty)
        #expect(controller.outcome(for: .inputMethod) == nil)
    }

    @Test func commonRepairActionCopyAndOutcomeTitlesStayScoped() {
        #expect(CommonRepairController.RepairAction.allCases.map(\.title) == [
            "刷新输入法切换", "刷新通知中心", "刷新 Spotlight", "清空系统剪贴板"
        ])
        #expect(CommonRepairController.RepairAction.clipboard.detail.contains("不等同于清除个人文档"))
        #expect(CommonRepairController.RepairAction.notificationCenter.detail.contains("不被删除"))
        #expect(CommonRepairController.Outcome.completed.title == "已完成")
        #expect(CommonRepairController.Outcome.skipped("原因").title == "跳过：原因")
        #expect(CommonRepairController.Outcome.failed("原因").title == "失败：原因")
    }

    @Test func commonRepairPreviewRendersOffscreenWithoutRunningCommands() {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let host = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 1000),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        host.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: CommonRepairToolView(preview: true))
        root.frame = CGRect(x: 0, y: 0, width: 900, height: 1000)
        host.contentView = root
        root.layoutSubtreeIfNeeded()
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
    }
}
