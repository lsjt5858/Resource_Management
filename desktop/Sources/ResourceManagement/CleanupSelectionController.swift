import Combine
import Foundation
import ResourceCore

struct CleanupSelectionTarget: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let path: String
    let isInTrash: Bool
}

enum CleanupSelectionOutcome: Equatable, Sendable {
    case movedToTrash
    case permanentlyDeleted
    case keptInTrash
    case blocked(String)
    case failed(String)

    var title: String {
        switch self {
        case .movedToTrash: return "已移到废纸篓"
        case .permanentlyDeleted: return "已永久删除"
        case .keptInTrash: return "保留在废纸篓"
        case .blocked(let reason): return "已阻止：\(reason)"
        case .failed(let reason): return "失败：\(reason)"
        }
    }
}

@MainActor
protocol CleanupSelectionBackend: AnyObject {
    var homeDirectory: URL { get }
    func trashItem(at url: URL) throws
    func permanentlyDelete(at url: URL) throws
}

@MainActor
final class ProcessCleanupSelectionBackend: CleanupSelectionBackend {
    typealias Handler = (URL) throws -> Void

    let homeDirectory: URL
    private let trashHandler: Handler
    private let deleteHandler: Handler

    init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        trashItem: @escaping Handler = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
        permanentlyDelete: @escaping Handler = { try FileManager.default.removeItem(at: $0) }
    ) {
        self.homeDirectory = home.standardizedFileURL
        self.trashHandler = trashItem
        self.deleteHandler = permanentlyDelete
    }

    func trashItem(at url: URL) throws {
        try trashHandler(url)
    }

    func permanentlyDelete(at url: URL) throws {
        try deleteHandler(url)
    }
}

/// F041 · 多选清理与移到废纸篓真实控制器。
///
/// - 只接受当前用户家目录内的目标；系统路径、家目录自身、相对穿越和重复目标由
///   `CleanupSelectionPlanner` 拒绝；
/// - 普通目标确认后通过 `FileManager.trashItem` 移到废纸篓；
/// - 已在废纸篓中的项目默认保留，只有独立永久删除确认后才执行永久删除；
/// - 父目录解析后必须仍位于家目录（永久删除还需位于 `~/.Trash` 内），拒绝符号链接逃逸。
@MainActor
final class CleanupSelectionController: ObservableObject {
    static let shared = CleanupSelectionController()

    private let backend: CleanupSelectionBackend

    init(backend: CleanupSelectionBackend = ProcessCleanupSelectionBackend()) {
        self.backend = backend
    }

    var homeDirectory: URL {
        backend.homeDirectory.standardizedFileURL
    }

    func targets(from files: [DiskReport.LargeFile]) -> [CleanupSelectionTarget] {
        files.map { target(for: $0) }
    }

    func target(for file: DiskReport.LargeFile) -> CleanupSelectionTarget {
        target(name: file.name, path: file.path)
    }

    func target(name: String, path: String) -> CleanupSelectionTarget {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        let relative = relativePath(for: standardized)
        let components = relative?.split(separator: "/") ?? []
        let containsTrash = components.contains(".Trash")
        return CleanupSelectionTarget(
            id: standardized,
            name: name,
            path: standardized,
            isInTrash: containsTrash
        )
    }

    func plan(
        for targets: [CleanupSelectionTarget],
        confirmed: Bool,
        permanentDeleteIDs: Set<String> = [],
        permanentDeleteConfirmed: Bool = false
    ) -> CleanupSelectionPlanner.Plan {
        let requests = targets.map { target in
            CleanupSelectionPlanner.Request(
                name: target.name,
                path: relativePath(for: target.path) ?? target.path,
                isInTrash: target.isInTrash,
                permanentDelete: target.isInTrash && permanentDeleteIDs.contains(target.id),
                confirmed: confirmed,
                permanentDeleteConfirmed: permanentDeleteConfirmed
            )
        }
        return CleanupSelectionPlanner.makePlan(requests)
    }

    @discardableResult
    func execute(
        targets: [CleanupSelectionTarget],
        confirmed: Bool,
        permanentDeleteIDs: Set<String> = [],
        permanentDeleteConfirmed: Bool = false
    ) -> [String: CleanupSelectionOutcome] {
        let plan = plan(
            for: targets,
            confirmed: confirmed,
            permanentDeleteIDs: permanentDeleteIDs,
            permanentDeleteConfirmed: permanentDeleteConfirmed
        )
        guard plan.batchIssues.isEmpty else { return [:] }
        var outcomes: [String: CleanupSelectionOutcome] = [:]
        guard plan.canProceed else {
            for (target, item) in zip(targets, plan.items) {
                let issues = item.issues.isEmpty
                    ? [CleanupSelectionPlanner.Issue.unconfirmed(target.name)]
                    : item.issues
                outcomes[target.id] = .blocked(issues.map(\.message).joined(separator: " "))
            }
            return outcomes
        }
        for (target, item) in zip(targets, plan.items) {
            switch item.action {
            case .keepInTrash:
                outcomes[target.id] = .keptInTrash
            case .moveToTrash:
                guard let url = safeURL(relativePath: item.path, inTrash: false) else {
                    outcomes[target.id] = .blocked("目标路径不安全，已阻止操作。")
                    continue
                }
                do {
                    try backend.trashItem(at: url)
                    outcomes[target.id] = .movedToTrash
                } catch {
                    outcomes[target.id] = .failed("无法移到废纸篓，请检查权限或目标是否已变化。")
                }
            case .permanentDeleteInTrash:
                guard let url = safeURL(relativePath: item.path, inTrash: true) else {
                    outcomes[target.id] = .blocked("目标路径不安全或不是可永久删除的废纸篓项目。")
                    continue
                }
                do {
                    try backend.permanentlyDelete(at: url)
                    outcomes[target.id] = .permanentlyDeleted
                } catch {
                    outcomes[target.id] = .failed("无法永久删除，请检查权限或目标是否已变化。")
                }
            }
        }
        return outcomes
    }

    private var normalizedHomePath: String {
        let path = homeDirectory.path
        return path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    private func relativePath(for absolutePath: String) -> String? {
        let standardized = URL(fileURLWithPath: absolutePath).standardizedFileURL.path
        let homePath = normalizedHomePath
        guard standardized.hasPrefix(homePath + "/") else { return nil }
        return String(standardized.dropFirst(homePath.count + 1))
    }

    private func safeURL(relativePath: String, inTrash: Bool) -> URL? {
        let home = homeDirectory.standardizedFileURL
        let url = home.appendingPathComponent(relativePath).standardizedFileURL
        let homePath = normalizedHomePath
        guard url.path.hasPrefix(homePath + "/") else { return nil }
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let homeResolved = home.resolvingSymlinksInPath().standardizedFileURL
        guard parent.path == homeResolved.path || parent.path.hasPrefix(homeResolved.path + "/") else {
            return nil
        }
        if inTrash {
            let trashDir = home.appendingPathComponent(".Trash", isDirectory: true)
            if let values = try? trashDir.resourceValues(forKeys: [.isSymbolicLinkKey]),
               values.isSymbolicLink == true {
                return nil
            }
            let trashRoot = trashDir.resolvingSymlinksInPath().standardizedFileURL
            guard trashRoot.path == homeResolved.path || trashRoot.path.hasPrefix(homeResolved.path + "/") else {
                return nil
            }
            guard parent.path == trashRoot.path || parent.path.hasPrefix(trashRoot.path + "/") else {
                return nil
            }
            if let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]),
               values.isSymbolicLink == true {
                return nil
            }
        }
        return url
    }
}
