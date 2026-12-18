import Foundation

/// F013 · 清理、卸载、优化与更新等操作的排队与互斥协调器。
///
/// 这是一个纯内存模型：同一时刻只允许一个独占操作处于活动状态，
/// 其余请求按到达顺序排队，并返回「当前操作结束后自动开始」提示。
/// 本版尚未接入任何真实清理、卸载、优化或更新执行命令，也不会修改文件或系统。
public actor OperationQueueCoordinator {
    public enum OperationKind: String, CaseIterable, Equatable, Sendable {
        case clean
        case uninstall
        case optimize
        case update
        case uninstaller
        case slim

        public var label: String {
            switch self {
            case .clean: return "清理"
            case .uninstall: return "卸载"
            case .optimize: return "优化"
            case .update: return "更新"
            case .uninstaller: return "安装包清理"
            case .slim: return "精简"
            }
        }
    }

    public struct Ticket: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let kind: OperationKind

        public init(id: UUID = UUID(), kind: OperationKind) {
            self.id = id
            self.kind = kind
        }
    }

    public enum Admission: Equatable, Sendable {
        case started(Ticket)
        /// `position` 为排队位置（从 1 开始）；`detail` 为固定提示「<当前操作>结束后自动开始」。
        case queued(Ticket, position: Int, active: OperationKind, detail: String)
    }

    public enum FinishOutcome: Equatable, Sendable {
        case finished(completed: Ticket, next: Ticket?)
        /// 票据不是当前活动操作（未开始、已排队、已取消或已结束）。
        case notActive
    }

    public struct Snapshot: Equatable, Sendable {
        public let active: Ticket?
        public let waiting: [Ticket]

        public init(active: Ticket?, waiting: [Ticket]) {
            self.active = active
            self.waiting = waiting
        }

        public var waitingKinds: [OperationKind] { waiting.map(\.kind) }
        public var isIdle: Bool { active == nil && waiting.isEmpty }
    }

    private var activeTicket: Ticket?
    private var waitingTickets: [Ticket] = []

    public init() {}

    /// 请求执行一个独占操作。空闲时立即开始；否则排队并返回当前操作提示。
    public func request(_ kind: OperationKind) -> Admission {
        let ticket = Ticket(kind: kind)
        if let active = activeTicket {
            waitingTickets.append(ticket)
            let detail = "\(active.kind.label)结束后自动开始"
            return .queued(
                ticket,
                position: waitingTickets.count,
                active: active.kind,
                detail: detail
            )
        }
        activeTicket = ticket
        return .started(ticket)
    }

    /// 标记活动操作结束，并按 FIFO 自动开始下一个排队操作。
    public func finish(_ ticket: Ticket) -> FinishOutcome {
        guard let active = activeTicket, active.id == ticket.id else {
            return .notActive
        }
        activeTicket = nil
        let next = waitingTickets.isEmpty ? nil : waitingTickets.removeFirst()
        activeTicket = next
        return .finished(completed: active, next: next)
    }

    /// 只能取消仍在排队的票据；活动操作必须通过 `finish` 结束，避免绕过清理收尾。
    public func cancel(_ ticket: Ticket) -> Bool {
        guard let index = waitingTickets.firstIndex(where: { $0.id == ticket.id }) else {
            return false
        }
        waitingTickets.remove(at: index)
        return true
    }

    public func snapshot() -> Snapshot {
        Snapshot(active: activeTicket, waiting: waitingTickets)
    }
}
