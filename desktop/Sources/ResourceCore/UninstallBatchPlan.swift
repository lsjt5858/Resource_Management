import Foundation

/// F020 · 批量卸载与仅清理数据只读计划模型。
///
/// 只生成可审阅的批量计划，不卸载应用、不删除任何数据：
/// - 同批中逐项选择「卸载并清理所选数据」或「仅清理数据（保留程序）」，逐项独立确认；
/// - 仅清理数据必须给出至少一个数据目标，且永远不会移除应用包；
/// - 数据目标必须是 home 下相对路径，拒绝绝对路径、`.`/`..` 与空段；
/// - 校验重复应用、重复或非法数据目标，以及跨应用共享同一数据目标（需人工拆分）。
public enum UninstallBatchPlanner {
    public enum Mode: String, CaseIterable, Equatable, Sendable {
        case removeAppAndSelectedData
        case clearDataOnly

        public var title: String {
            switch self {
            case .removeAppAndSelectedData: return "卸载并清理所选数据"
            case .clearDataOnly: return "仅清理数据（保留程序）"
            }
        }
    }

    public struct Request: Equatable, Sendable {
        public let name: String
        public let appPath: String
        public let bundleID: String?
        public let mode: Mode
        /// home 相对路径列表，如 `Library/Caches/com.example.app`。
        public let dataTargets: [String]
        public let isConfirmed: Bool

        public init(
            name: String,
            appPath: String,
            bundleID: String? = nil,
            mode: Mode,
            dataTargets: [String] = [],
            isConfirmed: Bool = false
        ) {
            self.name = name
            self.appPath = appPath
            self.bundleID = bundleID
            self.mode = mode
            self.dataTargets = dataTargets
            self.isConfirmed = isConfirmed
        }
    }

    public enum Issue: Equatable, Sendable {
        case emptyBatch
        case invalidAppPath(String)
        case duplicateApp(String)
        case invalidDataTarget(String)
        case duplicateDataTargetInItem(String)
        case unsafeDataTarget(String)
        case sharedDataTarget(target: String, apps: [String])
        case clearDataOnlyNeedsDataTargets(String)
        case unconfirmed(String)

        public var message: String {
            switch self {
            case .emptyBatch:
                return "尚未选择任何应用。"
            case .invalidAppPath(let name):
                return "\(name)：应用路径无效，不是以 .app 结尾的绝对路径。"
            case .duplicateApp(let name):
                return "\(name)：同一应用包路径在计划中重复出现。"
            case .invalidDataTarget(let target):
                return "\(target)：数据目标必须是非空的 home 相对路径。"
            case .duplicateDataTargetInItem(let target):
                return "\(target)：数据目标在同一应用中重复。"
            case .unsafeDataTarget(let target):
                return "\(target)：数据目标指向应用包自身，不能作为清理目标。"
            case .sharedDataTarget(let target, let apps):
                return "\(target)：被多个应用共享（\(apps.joined(separator: "、"))），需人工拆分。"
            case .clearDataOnlyNeedsDataTargets(let name):
                return "\(name)：仅清理数据时至少需要选择一个数据目标。"
            case .unconfirmed(let name):
                return "\(name)：尚未逐项确认。"
            }
        }
    }

    public struct Item: Identifiable, Equatable, Sendable {
        /// 规范化应用包路径，稳定唯一（重复项保留首个标识并附加序号区分）。
        public let id: String
        public let name: String
        public let appPath: String
        public let bundleID: String?
        public let mode: Mode
        public let dataTargets: [String]
        public let isConfirmed: Bool
        /// 仅当模式为卸载且路径有效时为 true；仅清理数据模式恒为 false。
        public let removesAppBundle: Bool
        public let issues: [Issue]

        public var isReady: Bool { issues.isEmpty }

        public init(
            id: String,
            name: String,
            appPath: String,
            bundleID: String?,
            mode: Mode,
            dataTargets: [String],
            isConfirmed: Bool,
            removesAppBundle: Bool,
            issues: [Issue]
        ) {
            self.id = id
            self.name = name
            self.appPath = appPath
            self.bundleID = bundleID
            self.mode = mode
            self.dataTargets = dataTargets
            self.isConfirmed = isConfirmed
            self.removesAppBundle = removesAppBundle
            self.issues = issues
        }
    }

    public struct Plan: Equatable, Sendable {
        public let items: [Item]
        public let batchIssues: [Issue]

        public var removeAppCount: Int {
            items.filter { $0.mode == .removeAppAndSelectedData }.count
        }
        public var clearDataOnlyCount: Int {
            items.filter { $0.mode == .clearDataOnly }.count
        }
        public var readyCount: Int { items.filter(\.isReady).count }
        public var unconfirmedCount: Int { items.filter { !$0.isConfirmed }.count }
        public var dataTargetCount: Int { items.reduce(0) { $0 + $1.dataTargets.count } }
        public var canProceed: Bool {
            batchIssues.isEmpty && !items.isEmpty && items.allSatisfy(\.isReady)
        }

        public init(items: [Item], batchIssues: [Issue]) {
            self.items = items
            self.batchIssues = batchIssues
        }
    }

    public static let scopeNote = "只生成只读批量计划，不执行卸载、不删除数据；逐项确认，同批中可分别处理。"

    public static func makePlan(_ requests: [Request]) -> Plan {
        guard !requests.isEmpty else {
            return Plan(items: [], batchIssues: [.emptyBatch])
        }

        var batchIssues: [Issue] = []
        var seenPaths: Set<String> = []
        var working: [(request: Request, normalizedPath: String, targets: [String], issues: [Issue], idSuffix: Int)] = []

        for (index, request) in requests.enumerated() {
            let name = request.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = name.isEmpty ? request.appPath : name
            var issues: [Issue] = []

            let rawPath = request.appPath.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedPath: String?
            if let validPath = validateAppPath(rawPath) {
                normalizedPath = validPath
                if !seenPaths.insert(validPath).inserted {
                    issues.append(.duplicateApp(displayName))
                }
            } else {
                normalizedPath = nil
                issues.append(.invalidAppPath(displayName))
            }

            var normalizedTargets: [String] = []
            var seenTargetsInItem: Set<String> = []
            for rawTarget in request.dataTargets {
                let trimmed = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let validTarget = validateDataTarget(trimmed) else {
                    issues.append(.invalidDataTarget(rawTarget))
                    continue
                }
                if !seenTargetsInItem.insert(validTarget).inserted {
                    issues.append(.duplicateDataTargetInItem(validTarget))
                    continue
                }
                if let normalizedPath, isTargetInsideAppBundle(target: validTarget, appPath: normalizedPath) {
                    issues.append(.unsafeDataTarget(validTarget))
                    continue
                }
                normalizedTargets.append(validTarget)
            }

            if request.mode == .clearDataOnly, normalizedTargets.isEmpty {
                issues.append(.clearDataOnlyNeedsDataTargets(displayName))
            }
            if !request.isConfirmed {
                issues.append(.unconfirmed(displayName))
            }

            working.append((
                request: Request(
                    name: displayName,
                    appPath: normalizedPath ?? rawPath,
                    bundleID: request.bundleID,
                    mode: request.mode,
                    dataTargets: normalizedTargets,
                    isConfirmed: request.isConfirmed
                ),
                normalizedPath: normalizedPath ?? rawPath,
                targets: normalizedTargets,
                issues: issues,
                idSuffix: index
            ))
        }

        // 跨应用共享同一数据目标时，所有涉及应用都标记为需人工拆分。
        var ownersByTarget: [String: [Int]] = [:]
        for (index, entry) in working.enumerated() {
            for target in entry.targets {
                ownersByTarget[target, default: []].append(index)
            }
        }
        for (target, owners) in ownersByTarget where owners.count > 1 {
            let names = owners.map { working[$0].request.name }.sorted()
            for owner in owners {
                working[owner].issues.append(.sharedDataTarget(target: target, apps: names))
            }
        }

        let items: [Item] = working.map { entry in
            let pathValid = validateAppPath(entry.request.appPath) != nil
            return Item(
                id: "\(entry.normalizedPath)#\(entry.idSuffix)",
                name: entry.request.name,
                appPath: entry.request.appPath,
                bundleID: entry.request.bundleID,
                mode: entry.request.mode,
                dataTargets: entry.targets,
                isConfirmed: entry.request.isConfirmed,
                removesAppBundle: entry.request.mode == .removeAppAndSelectedData && pathValid,
                issues: entry.issues
            )
        }
        return Plan(items: items, batchIssues: batchIssues)
    }

    private static func validateAppPath(_ raw: String) -> String? {
        guard raw.hasPrefix("/"), raw.count > 1, !raw.utf8.contains(0) else { return nil }
        guard !raw.split(separator: "/", omittingEmptySubsequences: false).contains("..") else {
            return nil
        }
        let standardized = URL(fileURLWithPath: raw).standardizedFileURL.path
        guard standardized.count > 1, standardized.lowercased().hasSuffix(".app") else { return nil }
        return standardized
    }

    private static func validateDataTarget(_ raw: String) -> String? {
        guard !raw.isEmpty,
              !raw.hasPrefix("/"),
              !raw.hasPrefix("~"),
              !raw.utf8.contains(0) else { return nil }
        let parts = raw.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            return nil
        }
        return parts.joined(separator: "/")
    }

    private static func isTargetInsideAppBundle(target: String, appPath: String) -> Bool {
        let absoluteTarget = "/" + target
        return absoluteTarget == appPath || appPath.hasPrefix(absoluteTarget + "/")
    }
}
