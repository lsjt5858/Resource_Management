import Combine
import Foundation
import ResourceCore

enum OperationQueueOutcome: Equatable, Sendable {
    case completed(String)
    case skipped(String)
    case failed(String)

    var title: String {
        switch self {
        case .completed(let detail): return detail.isEmpty ? "已完成" : "已完成：\(detail)"
        case .skipped(let detail): return "跳过：\(detail)"
        case .failed(let detail): return "失败：\(detail)"
        }
    }
}

struct OperationQueueDisplayItem: Identifiable, Equatable, Sendable {
    enum State: Equatable, Sendable {
        case running
        case waiting(position: Int)
        case finished(OperationQueueOutcome)
    }

    let id: UUID
    let kind: OperationQueueCoordinator.OperationKind
    let title: String
    let state: State
}

/// F013 · 操作排队与互斥真实执行控制器。
///
/// 使用 `OperationQueueCoordinator` 串行执行真实操作：同一时刻仅一个独占操作运行，
/// 并发请求按 FIFO 排队并给出「当前操作结束后自动开始」提示，排队项可取消；
/// 操作完成后自动启动下一项，并逐项保留结果。活动操作不可取消，避免绕过收尾。
@MainActor
final class OperationQueueCenterController: ObservableObject {
    static let shared = OperationQueueCenterController()

    @Published private(set) var active: OperationQueueDisplayItem?
    @Published private(set) var waiting: [OperationQueueDisplayItem] = []
    @Published private(set) var history: [OperationQueueDisplayItem] = []
    @Published private(set) var lastMessage: String?

    private let coordinator: OperationQueueCoordinator
    private var titles: [UUID: String] = [:]
    private var operations: [UUID: @MainActor () async -> OperationQueueOutcome] = [:]
    private var waiters: [UUID: CheckedContinuation<OperationQueueOutcome, Never>] = [:]
    private var runningTask: Task<Void, Never>?

    init(coordinator: OperationQueueCoordinator = OperationQueueCoordinator()) {
        self.coordinator = coordinator
    }

    func enqueue(
        kind: OperationQueueCoordinator.OperationKind,
        title: String,
        operation: @escaping @MainActor () async -> OperationQueueOutcome
    ) async -> OperationQueueOutcome {
        let admission = await coordinator.request(kind)
        let ticket: OperationQueueCoordinator.Ticket
        let started: Bool
        switch admission {
        case .started(let startedTicket):
            ticket = startedTicket
            started = true
        case .queued(let queuedTicket, _, _, let detail):
            ticket = queuedTicket
            started = false
            lastMessage = detail
        }
        titles[ticket.id] = title
        operations[ticket.id] = operation
        return await withCheckedContinuation { continuation in
            waiters[ticket.id] = continuation
            if started {
                startRunning(ticket)
            }
            Task { @MainActor in
                await self.refresh()
            }
        }
    }

    @discardableResult
    func cancelWaiting(_ ticketID: UUID) async -> Bool {
        let snapshot = await coordinator.snapshot()
        guard let ticket = snapshot.waiting.first(where: { $0.id == ticketID }) else { return false }
        guard await coordinator.cancel(ticket) else { return false }
        operations.removeValue(forKey: ticket.id)
        let title = titles.removeValue(forKey: ticket.id) ?? ticket.kind.label
        let item = OperationQueueDisplayItem(
            id: ticket.id,
            kind: ticket.kind,
            title: title,
            state: .finished(.skipped("已取消排队"))
        )
        history.append(item)
        trimHistory()
        if let waiter = waiters.removeValue(forKey: ticket.id) {
            waiter.resume(returning: .skipped("已取消排队"))
        }
        lastMessage = "已取消排队中的\(ticket.kind.label)操作。"
        await refresh()
        return true
    }

    private func startRunning(_ ticket: OperationQueueCoordinator.Ticket) {
        guard let operation = operations[ticket.id] else { return }
        runningTask = Task { @MainActor in
            let outcome = await operation()
            await finish(ticket: ticket, outcome: outcome)
        }
    }

    private func finish(ticket: OperationQueueCoordinator.Ticket, outcome: OperationQueueOutcome) async {
        let title = titles.removeValue(forKey: ticket.id) ?? ticket.kind.label
        operations.removeValue(forKey: ticket.id)
        let item = OperationQueueDisplayItem(
            id: ticket.id,
            kind: ticket.kind,
            title: title,
            state: .finished(outcome)
        )
        history.append(item)
        trimHistory()
        let result = await coordinator.finish(ticket)
        if let waiter = waiters.removeValue(forKey: ticket.id) {
            waiter.resume(returning: outcome)
        }
        switch result {
        case .finished(_, let next?):
            startRunning(next)
        case .finished, .notActive:
            runningTask = nil
        }
        await refresh()
    }

    private func refresh() async {
        let snapshot = await coordinator.snapshot()
        active = snapshot.active.map { ticket in
            OperationQueueDisplayItem(
                id: ticket.id,
                kind: ticket.kind,
                title: titles[ticket.id] ?? ticket.kind.label,
                state: .running
            )
        }
        waiting = snapshot.waiting.enumerated().map { index, ticket in
            OperationQueueDisplayItem(
                id: ticket.id,
                kind: ticket.kind,
                title: titles[ticket.id] ?? ticket.kind.label,
                state: .waiting(position: index + 1)
            )
        }
    }

    private func trimHistory() {
        if history.count > 20 {
            history.removeFirst(history.count - 20)
        }
    }
}
