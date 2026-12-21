import Combine
import Foundation
import ResourceCore

enum AISessionCleanupOutcome: Equatable, Sendable {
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
protocol AISessionCleanupBackend: AnyObject {
    var homeDirectory: URL { get }
    func now() -> Date
    func trashItem(at url: URL) throws
}

@MainActor
final class ProcessAISessionCleanupBackend: AISessionCleanupBackend {
    typealias TrashHandler = (URL) throws -> Void

    let homeDirectory: URL
    private let nowProvider: () -> Date
    private let trashHandler: TrashHandler

    init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        now: @escaping () -> Date = Date.init,
        trashItem: @escaping TrashHandler = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) {
        self.homeDirectory = home.standardizedFileURL
        self.nowProvider = now
        self.trashHandler = trashItem
    }

    func now() -> Date {
        nowProvider()
    }

    func trashItem(at url: URL) throws {
        try trashHandler(url)
    }
}

/// F124 / F126 / F159 · 文件型 AI 会话清理真实控制器。
///
/// - 只处理固定文件型会话目录：`.claude/projects`、`.codex/sessions`、
///   `.codex/archived_sessions`、`.pi/agent/sessions`；
/// - 扫描与执行前都按保留期重新核对普通文件与修改时间，不读取对话正文；
/// - 仅确认后把所选会话文件移到废纸篓；路径穿越、符号链接逃逸、来源不在固定目录
///   或目标已变化一律阻止；数据库型历史（Cursor 等）不在本控制器范围。
@MainActor
final class AISessionCleanupController: ObservableObject {
    static let shared = AISessionCleanupController()

    @Published private(set) var report: AIFileSessionCleanupAudit.Report?
    @Published private(set) var outcomes: [String: AISessionCleanupOutcome] = [:]
    @Published private(set) var lastMessage: String?

    private let backend: AISessionCleanupBackend

    init(backend: AISessionCleanupBackend = ProcessAISessionCleanupBackend()) {
        self.backend = backend
    }

    var homeDirectory: URL {
        backend.homeDirectory.standardizedFileURL
    }

    func scan(days: Int) async -> AIFileSessionCleanupAudit.Report {
        let home = backend.homeDirectory
        let now = backend.now()
        let result = await Task.detached(priority: .utility) {
            AIFileSessionCleanupAudit.retention(days: days, now: now, root: home)
        }.value
        report = result
        outcomes = [:]
        lastMessage = nil
        return result
    }

    func candidates(for tool: String) -> [AIFileSessionCleanupAudit.Session] {
        report?.candidates.filter { $0.tool == tool } ?? []
    }

    @discardableResult
    func execute(
        tool: String?,
        days: Int,
        selectedIDs: Set<String>,
        confirmed: Bool
    ) -> [String: AISessionCleanupOutcome] {
        guard confirmed else {
            let blocked: [String: AISessionCleanupOutcome] = Dictionary(
                uniqueKeysWithValues: selectedIDs.map { ($0, .blocked("尚未确认移到废纸篓。")) }
            )
            outcomes.merge(blocked) { _, new in new }
            return blocked
        }
        guard let report else {
            let blocked: [String: AISessionCleanupOutcome] = Dictionary(
                uniqueKeysWithValues: selectedIDs.map { ($0, .blocked("尚未扫描可清理会话。")) }
            )
            outcomes.merge(blocked) { _, new in new }
            return blocked
        }
        let selectedRecords = report.candidates.filter { record in
            (tool == nil || record.tool == tool) && selectedIDs.contains(record.id)
        }
        let knownIDs = Set(selectedRecords.map(\.id))
        var results: [String: AISessionCleanupOutcome] = [:]
        for id in selectedIDs where !knownIDs.contains(id) {
            results[id] = .blocked("候选已变化，请重新扫描。")
        }
        let now = backend.now()
        let threshold = Double(max(0, days)) * 86_400
        for record in selectedRecords {
            guard Self.isAllowed(record) else {
                results[record.id] = .blocked("来源不在支持的文件型会话目录内。")
                continue
            }
            guard let url = safeURL(for: record) else {
                results[record.id] = .blocked("目标路径不安全，已阻止操作。")
                continue
            }
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let type = attributes[.type] as? FileAttributeType,
                  type == .typeRegular,
                  let modified = attributes[.modificationDate] as? Date,
                  now.timeIntervalSince(modified) >= threshold else {
                results[record.id] = .blocked("目标已变化或不再满足保留期条件。")
                continue
            }
            do {
                try backend.trashItem(at: url)
                results[record.id] = .movedToTrash
            } catch {
                results[record.id] = .failed("无法移到废纸篓，请检查权限或目标是否已变化。")
            }
        }
        outcomes.merge(results) { _, new in new }
        lastMessage = nil
        return results
    }

    private static func isAllowed(_ record: AIFileSessionCleanupAudit.Session) -> Bool {
        switch (record.tool, record.source) {
        case ("Claude Code", ".claude/projects"),
             ("Codex", ".codex/sessions"),
             ("Codex", ".codex/archived_sessions"),
             ("Pi", ".pi/agent/sessions"):
            return true
        case ("Cursor 文本副本", ".cursor/projects"):
            return record.id.contains("/agent-transcripts/")
        default:
            return false
        }
    }

    private func safeURL(for record: AIFileSessionCleanupAudit.Session) -> URL? {
        let id = record.id
        let components = id.split(separator: "/", omittingEmptySubsequences: false)
        guard !id.hasPrefix("/"),
              !id.utf8.contains(0),
              !components.isEmpty,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              id.hasPrefix(record.source + "/") else {
            return nil
        }
        let home = backend.homeDirectory.standardizedFileURL
        let url = home.appendingPathComponent(id).standardizedFileURL
        let homePath = home.path.hasSuffix("/") ? String(home.path.dropLast()) : home.path
        guard url.path.hasPrefix(homePath + "/") else { return nil }
        let rootURL = home.appendingPathComponent(record.source, isDirectory: true)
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
