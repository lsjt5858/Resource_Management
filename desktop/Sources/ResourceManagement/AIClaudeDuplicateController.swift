import Combine
import Foundation
import ResourceCore

enum AIClaudeDuplicateOutcome: Equatable, Sendable {
    case movedToTrash
    case blocked(String)
    case failed(String)

    var title: String {
        switch self {
        case .movedToTrash: return "已移到废纸篓"
        case .blocked(let reason): return "已阻止：\(reason)"
        case .failed(let reason): return "失败：\(reason)"
        }
    }
}

@MainActor
protocol AIClaudeDuplicateBackend: AnyObject {
    var homeDirectory: URL { get }
    func trashItem(at url: URL) throws
}

@MainActor
final class ProcessAIClaudeDuplicateBackend: AIClaudeDuplicateBackend {
    typealias TrashHandler = (URL) throws -> Void

    let homeDirectory: URL
    private let trashHandler: TrashHandler

    init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        trashItem: @escaping TrashHandler = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) {
        self.homeDirectory = home.standardizedFileURL
        self.trashHandler = trashItem
    }

    func trashItem(at url: URL) throws {
        try trashHandler(url)
    }
}

/// F131 · Claude Code 重复对话清理真实控制器。
///
/// - 只扫描 `.claude/projects` 下 `.jsonl` 会话文件，同一文件名保留最新副本；
/// - 仅确认后把所选较旧副本移到废纸篓；
/// - 执行前复核重复副本与最新副本都存在、均为普通文件、非符号链接且最新副本不旧于所选副本；
/// - 路径穿越、符号链接逃逸、最新副本缺失或变化一律阻止。
@MainActor
final class AIClaudeDuplicateController: ObservableObject {
    static let shared = AIClaudeDuplicateController()

    @Published private(set) var report: AIClaudeDuplicateAudit.Report?
    @Published private(set) var outcomes: [String: AIClaudeDuplicateOutcome] = [:]
    @Published private(set) var lastMessage: String?

    private let backend: AIClaudeDuplicateBackend

    init(backend: AIClaudeDuplicateBackend = ProcessAIClaudeDuplicateBackend()) {
        self.backend = backend
    }

    var homeDirectory: URL {
        backend.homeDirectory.standardizedFileURL
    }

    func scan() async -> AIClaudeDuplicateAudit.Report {
        let home = backend.homeDirectory
        let result = await Task.detached(priority: .utility) {
            AIClaudeDuplicateAudit.local(home: home)
        }.value
        report = result
        outcomes = [:]
        lastMessage = nil
        return result
    }

    @discardableResult
    func execute(
        selectedIDs: Set<String>,
        confirmed: Bool
    ) -> [String: AIClaudeDuplicateOutcome] {
        guard confirmed else {
            let blocked: [String: AIClaudeDuplicateOutcome] = Dictionary(
                uniqueKeysWithValues: selectedIDs.map { ($0, .blocked("尚未确认移到废纸篓。")) }
            )
            outcomes.merge(blocked) { _, new in new }
            return blocked
        }
        guard let report else {
            let blocked: [String: AIClaudeDuplicateOutcome] = Dictionary(
                uniqueKeysWithValues: selectedIDs.map { ($0, .blocked("尚未扫描重复对话。")) }
            )
            outcomes.merge(blocked) { _, new in new }
            return blocked
        }
        let duplicates = report.duplicates.filter { selectedIDs.contains($0.id) }
        let knownIDs = Set(duplicates.map(\.id))
        var results: [String: AIClaudeDuplicateOutcome] = [:]
        for id in selectedIDs where !knownIDs.contains(id) {
            results[id] = .blocked("候选已变化，请重新扫描。")
        }
        for duplicate in duplicates {
            guard let selectedURL = safeURL(for: duplicate.path),
                  let keptURL = safeURL(for: duplicate.keptPath) else {
                results[duplicate.id] = .blocked("目标路径不安全，已阻止操作。")
                continue
            }
            guard let selectedMeta = fileMeta(selectedURL),
                  let keptMeta = fileMeta(keptURL) else {
                results[duplicate.id] = .blocked("最新副本或重复副本已不存在，已阻止删除。")
                continue
            }
            guard selectedURL.lastPathComponent == keptURL.lastPathComponent else {
                results[duplicate.id] = .blocked("会话文件名不一致，已阻止删除。")
                continue
            }
            guard keptMeta.modified >= selectedMeta.modified else {
                results[duplicate.id] = .blocked("最新副本已变化，已阻止删除。")
                continue
            }
            do {
                try backend.trashItem(at: selectedURL)
                results[duplicate.id] = .movedToTrash
            } catch {
                results[duplicate.id] = .failed("无法移到废纸篓，请检查权限或目标是否已变化。")
            }
        }
        outcomes.merge(results) { _, new in new }
        lastMessage = nil
        return results
    }

    private func fileMeta(_ url: URL) -> (modified: Date, isRegular: Bool)? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let type = attributes[.type] as? FileAttributeType,
              type == .typeRegular,
              let modified = attributes[.modificationDate] as? Date else {
            return nil
        }
        return (modified, true)
    }

    private func safeURL(for relative: String) -> URL? {
        let components = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard !relative.hasPrefix("/"),
              !relative.utf8.contains(0),
              !components.isEmpty,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              relative.hasPrefix(AIClaudeDuplicateAudit.source + "/"),
              relative.hasSuffix(".jsonl") else {
            return nil
        }
        let home = backend.homeDirectory.standardizedFileURL
        let url = home.appendingPathComponent(relative).standardizedFileURL
        let homePath = home.path.hasSuffix("/") ? String(home.path.dropLast()) : home.path
        guard url.path.hasPrefix(homePath + "/") else { return nil }
        let rootURL = home.appendingPathComponent(AIClaudeDuplicateAudit.source, isDirectory: true)
        if let values = try? rootURL.resourceValues(forKeys: [.isSymbolicLinkKey]),
           values.isSymbolicLink == true {
            return nil
        }
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let rootResolved = rootURL.resolvingSymlinksInPath().standardizedFileURL
        let homeResolved = home.resolvingSymlinksInPath().standardizedFileURL
        guard rootResolved.path == homeResolved.path || rootResolved.path.hasPrefix(homeResolved.path + "/") else {
            return nil
        }
        guard parent.path == rootResolved.path || parent.path.hasPrefix(rootResolved.path + "/") else {
            return nil
        }
        if let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]),
           values.isSymbolicLink == true {
            return nil
        }
        return url
    }
}
