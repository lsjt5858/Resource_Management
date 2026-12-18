import Foundation

/// F042 · 维护任务分组与结果报告模型。
///
/// 按「快速查看与内存 / 搜索 / 数据库 / 系统维护」四组汇总任务结果，
/// 区分完成、跳过、不需要与失败；只描述结果结构，不执行任何维护任务。
public enum MaintenanceReport {
    public enum Group: String, CaseIterable, Equatable, Sendable, Identifiable {
        case quickLookMemory
        case search
        case database
        case systemMaintenance

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .quickLookMemory: return "快速查看与内存"
            case .search: return "搜索"
            case .database: return "数据库"
            case .systemMaintenance: return "系统维护"
            }
        }
    }

    public enum Outcome: String, CaseIterable, Equatable, Sendable {
        case completed
        case skipped
        case notNeeded
        case failed

        public var title: String {
            switch self {
            case .completed: return "完成"
            case .skipped: return "跳过"
            case .notNeeded: return "不需要"
            case .failed: return "失败"
            }
        }
    }

    public struct TaskResult: Identifiable, Equatable, Sendable {
        public let id: String
        public let title: String
        public let group: Group
        public let outcome: Outcome
        /// 固定简述或跳过/失败原因；不包含命令输出或私人内容。
        public let detail: String?

        public init(
            id: String,
            title: String,
            group: Group,
            outcome: Outcome,
            detail: String? = nil
        ) {
            self.id = id
            self.title = title
            self.group = group
            self.outcome = outcome
            self.detail = detail
        }
    }

    public struct Counts: Equatable, Sendable {
        public let completed: Int
        public let skipped: Int
        public let notNeeded: Int
        public let failed: Int

        public var total: Int { completed + skipped + notNeeded + failed }

        public init(completed: Int, skipped: Int, notNeeded: Int, failed: Int) {
            self.completed = completed
            self.skipped = skipped
            self.notNeeded = notNeeded
            self.failed = failed
        }
    }

    public struct GroupSummary: Identifiable, Equatable, Sendable {
        public let group: Group
        public let counts: Counts

        public var id: String { group.id }
        public var total: Int { counts.total }
    }

    public struct Report: Equatable, Sendable {
        public let results: [TaskResult]

        public init(results: [TaskResult] = []) {
            self.results = results
        }

        /// 始终按固定分组顺序返回四个分组汇总，即使某组为空。
        public var groups: [GroupSummary] {
            Group.allCases.map { group in
                GroupSummary(group: group, counts: counts(in: group))
            }
        }

        public var totals: Counts {
            counts(for: results)
        }

        public func results(in group: Group) -> [TaskResult] {
            results.filter { $0.group == group }
        }

        public func counts(in group: Group) -> Counts {
            counts(for: results.filter { $0.group == group })
        }

        private func counts(for list: [TaskResult]) -> Counts {
            var completed = 0
            var skipped = 0
            var notNeeded = 0
            var failed = 0
            for result in list {
                switch result.outcome {
                case .completed: completed += 1
                case .skipped: skipped += 1
                case .notNeeded: notNeeded += 1
                case .failed: failed += 1
                }
            }
            return Counts(completed: completed, skipped: skipped, notNeeded: notNeeded, failed: failed)
        }
    }
}
