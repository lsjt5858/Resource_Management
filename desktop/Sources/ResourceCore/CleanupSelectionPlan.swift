import Foundation

/// F041 · 多选清理目标与移入废纸篓只读计划模型。
///
/// 只生成多选审查后的删除计划，不移动文件、不删除文件、不填满废纸篓：
/// - 普通目标确认后计划为移到废纸篓；
/// - 已在废纸篓中的项目若要永久删除，必须独立确认；
/// - 系统绝对路径、家目录自身、`.`/`..` 与符号主目录写法都不是可删除目标；
/// - 未处于废纸篓的路径不得声明为废纸篓项目，反之亦然。
public enum CleanupSelectionPlanner {
    public enum Action: String, Equatable, Sendable {
        case moveToTrash
        case permanentDeleteInTrash
        case keepInTrash

        public var title: String {
            switch self {
            case .moveToTrash: return "移到废纸篓"
            case .permanentDeleteInTrash: return "永久删除（已在废纸篓）"
            case .keepInTrash: return "保留在废纸篓（不删除）"
            }
        }
    }

    public struct Request: Equatable, Sendable {
        public let name: String
        /// home 相对路径；废纸篓内项目应以 `.Trash/` 开头。
        public let path: String
        public let isInTrash: Bool
        public let permanentDelete: Bool
        public let confirmed: Bool
        public let permanentDeleteConfirmed: Bool

        public init(
            name: String,
            path: String,
            isInTrash: Bool = false,
            permanentDelete: Bool = false,
            confirmed: Bool = false,
            permanentDeleteConfirmed: Bool = false
        ) {
            self.name = name
            self.path = path
            self.isInTrash = isInTrash
            self.permanentDelete = permanentDelete
            self.confirmed = confirmed
            self.permanentDeleteConfirmed = permanentDeleteConfirmed
        }
    }

    public enum Issue: Equatable, Sendable {
        case emptySelection
        case invalidTarget(String)
        case duplicateTarget(String)
        case permanentRequiresInTrash(String)
        case permanentRequiresSeparateConfirmation(String)
        case unconfirmed(String)

        public var message: String {
            switch self {
            case .emptySelection:
                return "尚未选择任何清理目标。"
            case .invalidTarget(let name):
                return "\(name)：目标不是合法的 home 相对路径，系统顶层或家目录不可作为普通删除目标。"
            case .duplicateTarget(let target):
                return "\(target)：同一清理目标重复出现。"
            case .permanentRequiresInTrash(let name):
                return "\(name)：只有已在废纸篓中的项目才可计划永久删除。"
            case .permanentRequiresSeparateConfirmation(let name):
                return "\(name)：永久删除废纸篓内项目需要独立的永久删除确认。"
            case .unconfirmed(let name):
                return "\(name)：尚未确认移入废纸篓。"
            }
        }
    }

    public struct Item: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let path: String
        public let action: Action
        public let issues: [Issue]

        public var isReady: Bool { issues.isEmpty }

        public init(id: String, name: String, path: String, action: Action, issues: [Issue]) {
            self.id = id
            self.name = name
            self.path = path
            self.action = action
            self.issues = issues
        }
    }

    public struct Plan: Equatable, Sendable {
        public let items: [Item]
        public let batchIssues: [Issue]

        public var moveToTrashCount: Int { items.filter { $0.action == .moveToTrash }.count }
        public var permanentDeleteCount: Int { items.filter { $0.action == .permanentDeleteInTrash }.count }
        public var keepInTrashCount: Int { items.filter { $0.action == .keepInTrash }.count }
        public var readyCount: Int { items.filter(\.isReady).count }
        public var canProceed: Bool {
            batchIssues.isEmpty && !items.isEmpty && items.allSatisfy(\.isReady)
        }

        public init(items: [Item], batchIssues: [Issue]) {
            self.items = items
            self.batchIssues = batchIssues
        }
    }

    public static let scopeNote = "只生成多选删除计划，不执行移到废纸篓或永久删除；永久删除仅针对已在废纸篓中的项目并要求独立确认，系统顶层与家目录不可作为目标。"

    public static func makePlan(_ requests: [Request]) -> Plan {
        guard !requests.isEmpty else {
            return Plan(items: [], batchIssues: [.emptySelection])
        }
        var seen: Set<String> = []
        var items: [Item] = []

        for (index, request) in requests.enumerated() {
            let name = request.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = name.isEmpty ? request.path : name
            var issues: [Issue] = []

            let validPath = validateTarget(request.path, isInTrash: request.isInTrash)
            let normalized = validPath ?? request.path
            if validPath == nil {
                issues.append(.invalidTarget(displayName))
            } else if !seen.insert(normalized).inserted {
                issues.append(.duplicateTarget(normalized))
            }

            let action: Action
            if request.isInTrash {
                if request.permanentDelete {
                    action = .permanentDeleteInTrash
                    if !request.permanentDeleteConfirmed {
                        issues.append(.permanentRequiresSeparateConfirmation(displayName))
                    }
                } else {
                    action = .keepInTrash
                }
            } else {
                action = .moveToTrash
                if request.permanentDelete {
                    issues.append(.permanentRequiresInTrash(displayName))
                }
                if !request.confirmed {
                    issues.append(.unconfirmed(displayName))
                }
            }

            items.append(Item(
                id: "\(normalized)#\(index)",
                name: displayName,
                path: normalized,
                action: action,
                issues: issues
            ))
        }
        return Plan(items: items, batchIssues: [])
    }

    private static func validateTarget(_ raw: String, isInTrash: Bool) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("/"),
              !trimmed.hasPrefix("~"),
              !trimmed.utf8.contains(0) else { return nil }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            return nil
        }
        let normalized = parts.joined(separator: "/")
        if isInTrash {
            guard normalized.hasPrefix(".Trash/"), parts.count >= 2 else { return nil }
        } else {
            guard normalized != ".Trash", !normalized.hasPrefix(".Trash/") else { return nil }
        }
        return normalized
    }
}
