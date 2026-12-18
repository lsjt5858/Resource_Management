import Foundation

/// F033 · 批量更新、退出与重试的状态追踪模型。
///
/// 只维护单项进度与结果，不执行更新、不退出应用、不重试真实网络请求：
/// - 每项按渠道独立记录，一个渠道失败不会把其他项或渠道标记为完成/最新；
/// - 支持待更新 → 更新中 → 需先退出 → 更新中 → 完成 的流程；
/// - 失败项可单独或批量重置为待更新以便重试，并汇总未完成与失败项；
/// - 取消只允许针对待更新或需先退出的未执行项，不允许直接把运行中的项标为取消。
public enum BatchUpdateTracker {
    public enum Status: Equatable, Sendable {
        case pending
        case running
        case needsClose
        case completed
        case failed(String)
        case skipped(String)
        case cancelled

        public var title: String {
            switch self {
            case .pending: return "待更新"
            case .running: return "更新中"
            case .needsClose: return "需先退出"
            case .completed: return "已完成"
            case .failed: return "失败"
            case .skipped: return "跳过"
            case .cancelled: return "已取消"
            }
        }

        public var detail: String? {
            switch self {
            case .failed(let reason), .skipped(let reason): return reason
            default: return nil
            }
        }

        public var isTerminal: Bool {
            switch self {
            case .completed, .failed, .skipped, .cancelled: return true
            case .pending, .running, .needsClose: return false
            }
        }

        public var isSuccess: Bool {
            if case .completed = self { return true }
            return false
        }
    }

    public struct Item: Identifiable, Equatable, Sendable {
        public let id: String
        public let title: String
        public let channel: String
        public var status: Status

        public init(id: String, title: String, channel: String, status: Status = .pending) {
            self.id = id
            self.title = title
            self.channel = channel
            self.status = status
        }
    }

    public struct ChannelSummary: Identifiable, Equatable, Sendable {
        public let channel: String
        public let total: Int
        public let completed: Int
        public let failed: Int
        public let skipped: Int
        public let cancelled: Int
        public let unfinished: Int

        public var id: String { channel }
    }

    public struct Report: Equatable, Sendable {
        public let items: [Item]

        public var completedItems: [Item] {
            items.filter { $0.status.isSuccess }
        }
        public var failedItems: [Item] {
            items.filter { if case .failed = $0.status { return true }; return false }
        }
        /// 未完成项：待更新、更新中、需先退出与失败（失败仍待重试/处理）。
        public var unfinishedItems: [Item] {
            items.filter { item in
                switch item.status {
                case .pending, .running, .needsClose, .failed: return true
                case .completed, .skipped, .cancelled: return false
                }
            }
        }
        public var needsCloseItems: [Item] {
            items.filter { $0.status == .needsClose }
        }
        public var settled: Bool {
            items.allSatisfy { $0.status.isTerminal }
        }
        public var allCompleted: Bool {
            !items.isEmpty && items.allSatisfy { $0.status.isSuccess }
        }
        public var channelSummaries: [ChannelSummary] {
            var order: [String] = []
            var grouped: [String: [Item]] = [:]
            for item in items {
                if grouped[item.channel] == nil { order.append(item.channel) }
                grouped[item.channel, default: []].append(item)
            }
            return order.map { channel in
                let list = grouped[channel] ?? []
                return ChannelSummary(
                    channel: channel,
                    total: list.count,
                    completed: list.filter { $0.status.isSuccess }.count,
                    failed: list.filter { if case .failed = $0.status { return true }; return false }.count,
                    skipped: list.filter { if case .skipped = $0.status { return true }; return false }.count,
                    cancelled: list.filter { $0.status == .cancelled }.count,
                    unfinished: list.filter { item in
                        switch item.status {
                        case .pending, .running, .needsClose, .failed: return true
                        case .completed, .skipped, .cancelled: return false
                        }
                    }.count
                )
            }
        }
    }

    public struct State: Equatable, Sendable {
        public private(set) var items: [Item]

        public init(items: [Item]) {
            self.items = items
        }

        public var report: Report { Report(items: items) }

        @discardableResult
        public mutating func start(_ id: String) -> Bool {
            update(id) { status in
                status == .pending || status == .needsClose
            } to: { _ in .running }
        }

        @discardableResult
        public mutating func requireClose(_ id: String) -> Bool {
            update(id) { status in
                status == .pending || status == .running
            } to: { _ in .needsClose }
        }

        @discardableResult
        public mutating func complete(_ id: String) -> Bool {
            update(id) { status in
                status == .running
            } to: { _ in .completed }
        }

        @discardableResult
        public mutating func fail(_ id: String, reason: String) -> Bool {
            let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            let message = trimmed.isEmpty ? "失败" : trimmed
            return update(id) { status in
                status == .running || status == .needsClose
            } to: { _ in .failed(message) }
        }

        @discardableResult
        public mutating func skip(_ id: String, reason: String) -> Bool {
            let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            let message = trimmed.isEmpty ? "跳过" : trimmed
            return update(id) { status in
                status == .pending || status == .needsClose
            } to: { _ in .skipped(message) }
        }

        @discardableResult
        public mutating func cancel(_ id: String) -> Bool {
            update(id) { status in
                status == .pending || status == .needsClose
            } to: { _ in .cancelled }
        }

        /// 仅将失败项重置为待更新，返回按原顺序排列的受影响 id。
        @discardableResult
        public mutating func retryFailed() -> [String] {
            var retried: [String] = []
            for index in items.indices {
                if case .failed = items[index].status {
                    items[index].status = .pending
                    retried.append(items[index].id)
                }
            }
            return retried
        }

        /// 将指定的失败或已取消项重置为待更新；其他状态不允许重置。
        @discardableResult
        public mutating func retry(_ id: String) -> Bool {
            update(id) { status in
                switch status {
                case .failed, .cancelled: return true
                default: return false
                }
            } to: { _ in .pending }
        }

        private mutating func update(
            _ id: String,
            allowed: (Status) -> Bool,
            to newStatus: (Status) -> Status
        ) -> Bool {
            guard let index = items.firstIndex(where: { $0.id == id }),
                  allowed(items[index].status) else { return false }
            items[index].status = newStatus(items[index].status)
            return true
        }
    }
}
