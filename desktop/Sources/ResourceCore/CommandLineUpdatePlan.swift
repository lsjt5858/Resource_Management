import Foundation

/// F032 · 命令行包批量更新只读队列计划模型。
///
/// 只生成 Homebrew formula 与受支持 AI CLI 的更新队列，不执行 brew/CLI 升级，
/// 也不关闭任何正在使用的工具：
/// - 无可用版本或已是最新版本的包跳过并记录原因；
/// - 不受支持的 AI CLI、空名称与重复条目不进入队列；
/// - 正在运行的工具仍进入队列，但标记「需先退出」，并汇总待关闭名称。
public enum CommandLineUpdatePlanner {
    public enum Kind: String, CaseIterable, Equatable, Sendable {
        case homebrewFormula
        case aiCLI

        public var title: String {
            switch self {
            case .homebrewFormula: return "Homebrew formula"
            case .aiCLI: return "AI CLI"
            }
        }
    }

    public struct Package: Identifiable, Equatable, Sendable {
        public let id: String
        public let kind: Kind
        public let installedVersion: String
        public let availableVersion: String
        public let isRunning: Bool
        public let isSupported: Bool

        public init(
            id: String,
            kind: Kind,
            installedVersion: String,
            availableVersion: String,
            isRunning: Bool = false,
            isSupported: Bool = true
        ) {
            self.id = id
            self.kind = kind
            self.installedVersion = installedVersion
            self.availableVersion = availableVersion
            self.isRunning = isRunning
            self.isSupported = isSupported
        }
    }

    public struct PlannedUpdate: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let kind: Kind
        public let requiresCloseFirst: Bool
        /// 队列位置（从 1 开始）；跳过项为 nil。
        public let position: Int?
        /// 跳过原因；进入队列时为 nil。
        public let reason: String?

        public init(
            id: String,
            name: String,
            kind: Kind,
            requiresCloseFirst: Bool,
            position: Int?,
            reason: String?
        ) {
            self.id = id
            self.name = name
            self.kind = kind
            self.requiresCloseFirst = requiresCloseFirst
            self.position = position
            self.reason = reason
        }
    }

    public struct Plan: Equatable, Sendable {
        public let queue: [PlannedUpdate]
        public let skipped: [PlannedUpdate]

        public var queuedCount: Int { queue.count }
        public var skippedCount: Int { skipped.count }
        public var requiresCloseNames: [String] {
            queue.filter(\.requiresCloseFirst).map(\.name)
        }

        public init(queue: [PlannedUpdate], skipped: [PlannedUpdate]) {
            self.queue = queue
            self.skipped = skipped
        }
    }

    public static let note = "只生成命令行更新队列计划，不执行 brew/CLI 升级、不关闭任何正在使用的工具；正在使用的工具会标记需先退出。"

    public static func makePlan(_ packages: [Package]) -> Plan {
        var queue: [PlannedUpdate] = []
        var skipped: [PlannedUpdate] = []
        var seen: Set<String> = []

        for package in packages {
            let rawID = package.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawID.isEmpty else {
                skipped.append(PlannedUpdate(
                    id: "invalid:\(skipped.count)",
                    name: "未命名包",
                    kind: package.kind,
                    requiresCloseFirst: false,
                    position: nil,
                    reason: "包名称为空"
                ))
                continue
            }
            if !seen.insert(rawID).inserted {
                skipped.append(PlannedUpdate(
                    id: "\(rawID)#dup#\(skipped.count)",
                    name: rawID,
                    kind: package.kind,
                    requiresCloseFirst: false,
                    position: nil,
                    reason: "重复条目"
                ))
                continue
            }
            if package.kind == .aiCLI && !package.isSupported {
                skipped.append(PlannedUpdate(
                    id: rawID,
                    name: rawID,
                    kind: package.kind,
                    requiresCloseFirst: false,
                    position: nil,
                    reason: "不受支持的 AI CLI"
                ))
                continue
            }
            let available = package.availableVersion.trimmingCharacters(in: .whitespacesAndNewlines)
            let installed = package.installedVersion.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !available.isEmpty else {
                skipped.append(PlannedUpdate(
                    id: rawID,
                    name: rawID,
                    kind: package.kind,
                    requiresCloseFirst: false,
                    position: nil,
                    reason: "无可用版本"
                ))
                continue
            }
            if available == installed {
                skipped.append(PlannedUpdate(
                    id: rawID,
                    name: rawID,
                    kind: package.kind,
                    requiresCloseFirst: false,
                    position: nil,
                    reason: "已是最新版本"
                ))
                continue
            }
            let position = queue.count + 1
            queue.append(PlannedUpdate(
                id: rawID,
                name: rawID,
                kind: package.kind,
                requiresCloseFirst: package.isRunning,
                position: position,
                reason: nil
            ))
        }

        return Plan(queue: queue, skipped: skipped)
    }
}
