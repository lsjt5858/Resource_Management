import Foundation
import Testing
@testable import ResourceCore

// F013 · 排队与互斥共享协调器。只用内存模型，不启动真实清理、卸载、优化或更新。

@Test func operationQueueRunsFirstImmediatelyAndQueuesConflictsFIFO() async {
    let queue = OperationQueueCoordinator()

    let firstAdmission = await queue.request(.clean)
    guard case .started(let clean) = firstAdmission else {
        Issue.record("空闲时第一个操作应立即开始")
        return
    }
    #expect(clean.kind == .clean)

    let secondAdmission = await queue.request(.uninstall)
    guard case .queued(let uninstall, let position1, let active1, let detail1) = secondAdmission else {
        Issue.record("已有活动操作时第二个请求应排队")
        return
    }
    #expect(position1 == 1)
    #expect(active1 == .clean)
    #expect(detail1 == "清理结束后自动开始")

    let thirdAdmission = await queue.request(.update)
    guard case .queued(let update, let position2, let active2, let detail2) = thirdAdmission else {
        Issue.record("第三个请求应继续排队")
        return
    }
    #expect(position2 == 2)
    #expect(active2 == .clean)
    #expect(detail2 == "清理结束后自动开始")

    let queuedSnapshot = await queue.snapshot()
    #expect(queuedSnapshot.active?.id == clean.id)
    #expect(queuedSnapshot.waitingKinds == [.uninstall, .update])
    #expect(queuedSnapshot.isIdle == false)

    #expect(await queue.finish(clean) == .finished(completed: clean, next: uninstall))
    let secondSnapshot = await queue.snapshot()
    #expect(secondSnapshot.active?.id == uninstall.id)
    #expect(secondSnapshot.waitingKinds == [.update])

    #expect(await queue.finish(uninstall) == .finished(completed: uninstall, next: update))
    let thirdSnapshot = await queue.snapshot()
    #expect(thirdSnapshot.active?.id == update.id)
    #expect(thirdSnapshot.waitingKinds.isEmpty)

    #expect(await queue.finish(update) == .finished(completed: update, next: nil))
    let idleSnapshot = await queue.snapshot()
    #expect(idleSnapshot == OperationQueueCoordinator.Snapshot(active: nil, waiting: []))
    #expect(idleSnapshot.isIdle)
}

@Test func operationQueueRejectsInvalidFinishAndOnlyCancelsQueuedTickets() async {
    let queue = OperationQueueCoordinator()
    guard case .started(let optimize) = await queue.request(.optimize) else {
        Issue.record("应开始优化操作")
        return
    }
    guard case .queued(let clean, _, _, _) = await queue.request(.clean) else {
        Issue.record("清理应排队")
        return
    }
    guard case .queued(let slim, _, _, _) = await queue.request(.slim) else {
        Issue.record("精简应排队")
        return
    }

    // 活动操作与未知票据都不可取消。
    #expect(await queue.cancel(optimize) == false)
    #expect(await queue.cancel(OperationQueueCoordinator.Ticket(kind: .update)) == false)
    // 排队票据可取消，后续排队位置按实际队列重新计算。
    #expect(await queue.cancel(clean))
    #expect(await queue.cancel(clean) == false)
    #expect(await queue.snapshot().waitingKinds == [.slim])

    guard case .queued(let uninstall, let position, let active, let detail) = await queue.request(.uninstall) else {
        Issue.record("卸载应排队")
        return
    }
    #expect(position == 2)
    #expect(active == .optimize)
    #expect(detail == "优化结束后自动开始")

    let wrong = OperationQueueCoordinator.Ticket(kind: .optimize)
    #expect(await queue.finish(wrong) == .notActive)
    #expect(await queue.finish(uninstall) == .notActive)
    #expect(await queue.snapshot().active?.id == optimize.id)

    #expect(await queue.finish(optimize) == .finished(completed: optimize, next: slim))
    #expect(await queue.cancel(slim) == false)
    #expect(await queue.snapshot().waitingKinds == [.uninstall])
    #expect(await queue.finish(slim) == .finished(completed: slim, next: uninstall))
    #expect(await queue.finish(uninstall) == .finished(completed: uninstall, next: nil))
    #expect(await queue.finish(uninstall) == .notActive)
}

@Test func operationQueueKindsHaveStableLabelsAndSnapshotHelpers() {
    #expect(OperationQueueCoordinator.OperationKind.allCases.map(\.rawValue) == [
        "clean", "uninstall", "optimize", "update", "uninstaller", "slim"
    ])
    #expect(OperationQueueCoordinator.OperationKind.allCases.map(\.label) == [
        "清理", "卸载", "优化", "更新", "安装包清理", "精简"
    ])
    let tickets = [
        OperationQueueCoordinator.Ticket(kind: .clean),
        OperationQueueCoordinator.Ticket(kind: .update)
    ]
    let snapshot = OperationQueueCoordinator.Snapshot(active: tickets[0], waiting: [tickets[1]])
    #expect(snapshot.waitingKinds == [.update])
    #expect(snapshot.isIdle == false)
    #expect(OperationQueueCoordinator.Snapshot(active: nil, waiting: []).isIdle)
    #expect(tickets[0].id != tickets[1].id)
}
