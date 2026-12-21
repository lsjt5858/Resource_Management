import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor private final class TestGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var opened = false

    func wait() async {
        if opened { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func open() {
        opened = true
        continuation?.resume()
        continuation = nil
    }
}

@MainActor @Suite struct OperationQueueCenterTests {
    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }

    @Test func queueRunsOperationsSeriallyInFIFOAndReportsActiveWait() async {
        let queue = OperationQueueCenterController()
        let gate = TestGate()
        let first = Task {
            await queue.enqueue(kind: .clean, title: "清理任务") {
                await gate.wait()
                return .completed("清理完成")
            }
        }
        await waitUntil { queue.active?.title == "清理任务" }
        let second = Task {
            await queue.enqueue(kind: .update, title: "更新任务") {
                .completed("更新完成")
            }
        }
        await waitUntil { queue.waiting.count == 1 }
        #expect(queue.waiting.first?.title == "更新任务")
        #expect(queue.waiting.first?.state == .waiting(position: 1))
        #expect(queue.lastMessage == "清理结束后自动开始")

        gate.open()
        let firstOutcome = await first.value
        let secondOutcome = await second.value
        #expect(firstOutcome == .completed("清理完成"))
        #expect(secondOutcome == .completed("更新完成"))
        await waitUntil { queue.active == nil && queue.waiting.isEmpty }
        #expect(queue.history.map(\.title) == ["清理任务", "更新任务"])
    }

    @Test func queueCancelsOnlyWaitingTickets() async {
        let queue = OperationQueueCenterController()
        let gate = TestGate()
        let first = Task {
            await queue.enqueue(kind: .optimize, title: "优化任务") {
                await gate.wait()
                return .completed("优化完成")
            }
        }
        await waitUntil { queue.active?.title == "优化任务" }
        let activeID = try! #require(queue.active?.id)
        let activeCancelled = await queue.cancelWaiting(activeID)
        #expect(!activeCancelled)

        let second = Task {
            await queue.enqueue(kind: .uninstall, title: "卸载任务") {
                .completed("不应执行")
            }
        }
        await waitUntil { queue.waiting.count == 1 }
        let waitingID = try! #require(queue.waiting.first?.id)
        let cancelled = await queue.cancelWaiting(waitingID)
        #expect(cancelled)
        #expect(queue.waiting.isEmpty)
        let secondOutcome = await second.value
        #expect(secondOutcome == .skipped("已取消排队"))

        gate.open()
        _ = await first.value
        await waitUntil { queue.active == nil }
        #expect(queue.history.contains { $0.title == "卸载任务" && $0.state == .finished(.skipped("已取消排队")) })
        #expect(queue.history.contains { $0.title == "优化任务" })
    }

    @Test func operationQueuePreviewRendersOffscreenWithoutRunningOperations() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let view = OperationQueueView(preview: true)
        let host = NSHostingView(rootView: view.frame(width: 720, height: 420))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 420),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!window.isVisible && !app.isActive)
    }
}
