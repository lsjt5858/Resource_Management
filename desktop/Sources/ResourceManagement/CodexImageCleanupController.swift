import Combine
import Foundation

struct CodexOrphanImageFolder: Identifiable, Equatable, Sendable {
    let id: String
    let sessionID: String
    let relativePath: String
    let fileCount: Int
    let logicalBytes: UInt64
    let lastModified: Date?
}

enum CodexImageCleanupOutcome: Equatable, Sendable {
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
protocol CodexImageCleanupBackend: AnyObject {
    var homeDirectory: URL { get }
    func scan() -> (folders: [CodexOrphanImageFolder], incomplete: [String])
    func trashItem(at url: URL) throws
}

@MainActor
final class ProcessCodexImageCleanupBackend: CodexImageCleanupBackend {
    typealias TrashHandler = (URL) throws -> Void

    let homeDirectory: URL
    private let trashHandler: TrashHandler
    private let fileManager = FileManager.default

    init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        trashItem: @escaping TrashHandler = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) {
        self.homeDirectory = home.standardizedFileURL
        self.trashHandler = trashItem
    }

    func scan() -> (folders: [CodexOrphanImageFolder], incomplete: [String]) {
        var incomplete: [String] = []
        let imagesRoot = homeDirectory.appendingPathComponent(".codex/generated_images", isDirectory: true)
        guard isRealDirectory(imagesRoot) else {
            if fileManager.fileExists(atPath: imagesRoot.path) {
                incomplete.append(".codex/generated_images 不是真实目录或为符号链接，未跟随")
            }
            return ([], incomplete)
        }
        var sessionNames: [String] = []
        var referenceComplete = true
        for relative in [".codex/sessions", ".codex/archived_sessions"] {
            let root = homeDirectory.appendingPathComponent(relative, isDirectory: true)
            if !fileManager.fileExists(atPath: root.path) { continue }
            guard isRealDirectory(root) else {
                incomplete.append("\(relative) 不是真实目录或为符号链接，未跟随")
                referenceComplete = false
                continue
            }
            let result = collectNames(root: root, relative: relative)
            sessionNames += result.names
            if !result.complete {
                referenceComplete = false
                incomplete.append("\(relative) 会话引用检查不完整")
            }
        }
        let indexURL = homeDirectory.appendingPathComponent(".codex/session_index.jsonl")
        var indexText: String?
        if fileManager.fileExists(atPath: indexURL.path) {
            if isSymbolicLink(indexURL) {
                incomplete.append("跳过符号链接：.codex/session_index.jsonl")
                referenceComplete = false
            } else if let attributes = try? fileManager.attributesOfItem(atPath: indexURL.path),
                      let size = (attributes[.size] as? NSNumber)?.uint64Value,
                      size <= 4 * 1024 * 1024,
                      let data = try? Data(contentsOf: indexURL, options: [.mappedIfSafe]) {
                indexText = String(data: data, encoding: .utf8)
            } else {
                incomplete.append(".codex/session_index.jsonl 过大或无法读取，会话引用检查不完整")
                referenceComplete = false
            }
        }
        guard referenceComplete else {
            incomplete.append("会话引用检查不完整，未列出图片候选")
            return ([], incomplete)
        }
        var folders: [CodexOrphanImageFolder] = []
        guard let children = try? fileManager.contentsOfDirectory(at: imagesRoot, includingPropertiesForKeys: nil) else {
            incomplete.append("无法读取 .codex/generated_images")
            return ([], incomplete)
        }
        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let sessionID = child.lastPathComponent
            guard isRealDirectory(child) else {
                if isSymbolicLink(child) {
                    incomplete.append("跳过符号链接：.codex/generated_images/\(sessionID)")
                } else {
                    incomplete.append("跳过非目录项：.codex/generated_images/\(sessionID)")
                }
                continue
            }
            let referenced = sessionNames.contains { $0.contains(sessionID) }
                || indexText?.contains(sessionID) == true
            guard !referenced else { continue }
            let measured = measure(child)
            folders.append(
                CodexOrphanImageFolder(
                    id: ".codex/generated_images/\(sessionID)",
                    sessionID: sessionID,
                    relativePath: ".codex/generated_images/\(sessionID)",
                    fileCount: measured.count,
                    logicalBytes: measured.bytes,
                    lastModified: measured.lastModified
                )
            )
        }
        return (folders, incomplete)
    }

    func trashItem(at url: URL) throws {
        try trashHandler(url)
    }

    private func collectNames(root: URL, relative: String) -> (names: [String], complete: Bool) {
        var names: [String] = []
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: [],
            errorHandler: { _, _ in false }
        ) else {
            return ([], false)
        }
        var count = 0
        var complete = true
        while let url = enumerator.nextObject() as? URL {
            count += 1
            if count > 5_000 {
                complete = false
                break
            }
            if isSymbolicLink(url) {
                enumerator.skipDescendants()
                continue
            }
            names.append(url.lastPathComponent)
        }
        return (names, complete)
    }

    private func measure(_ directory: URL) -> (count: Int, bytes: UInt64, lastModified: Date?) {
        let directoryModified = (try? directory.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .isSymbolicLinkKey],
            options: [],
            errorHandler: { _, _ in false }
        ) else {
            return (0, 0, directoryModified)
        }
        var count = 0
        var bytes: UInt64 = 0
        var latest = directoryModified
        var visited = 0
        while let url = enumerator.nextObject() as? URL {
            visited += 1
            if visited > 2_000 { break }
            if isSymbolicLink(url) {
                enumerator.skipDescendants()
                continue
            }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isRegularFile == true else { continue }
            count += 1
            bytes &+= UInt64(max(0, values.fileSize ?? 0))
            if let modified = values.contentModificationDate, latest == nil || modified > latest! {
                latest = modified
            }
        }
        return (count, bytes, latest)
    }

    private func isSymbolicLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    }

    private func isRealDirectory(_ url: URL) -> Bool {
        guard !isSymbolicLink(url) else { return false }
        return (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }
}

/// F127 · 已删除对话的 Codex 图片清理控制器。
///
/// 只处理 `~/.codex/generated_images/<session-id>/` 目录：仅当 `<session-id>` 不存在于
/// `.codex/sessions`、`.codex/archived_sessions` 文件名或 `.codex/session_index.jsonl`
/// 时才列为候选；确认后移到废纸篓；引用检查不完整时不列候选；不读取对话正文。
@MainActor
final class CodexImageCleanupController: ObservableObject {
    static let shared = CodexImageCleanupController()

    @Published private(set) var folders: [CodexOrphanImageFolder] = []
    @Published private(set) var incomplete: [String] = []
    @Published private(set) var outcomes: [String: CodexImageCleanupOutcome] = [:]
    @Published private(set) var lastMessage: String?

    private let backend: CodexImageCleanupBackend

    init(backend: CodexImageCleanupBackend = ProcessCodexImageCleanupBackend()) {
        self.backend = backend
    }

    func refresh() {
        let result = backend.scan()
        folders = result.folders
        incomplete = result.incomplete
        outcomes = [:]
        lastMessage = nil
    }

    @discardableResult
    func execute(selectedIDs: Set<String>, confirmed: Bool) -> [String: CodexImageCleanupOutcome] {
        guard confirmed else {
            let blocked: [String: CodexImageCleanupOutcome] = Dictionary(
                uniqueKeysWithValues: selectedIDs.map { ($0, .blocked("尚未确认移到废纸篓。")) }
            )
            outcomes.merge(blocked) { _, new in new }
            return blocked
        }
        let latest = backend.scan()
        let currentIDs = Set(latest.folders.map(\.id))
        let selected = latest.folders.filter { selectedIDs.contains($0.id) }
        var results: [String: CodexImageCleanupOutcome] = [:]
        for id in selectedIDs where !currentIDs.contains(id) {
            results[id] = .blocked("候选已变化（对话可能仍存在或图片目录已移除），请重新扫描。")
        }
        for folder in selected {
            guard let url = safeURL(for: folder.relativePath) else {
                results[folder.id] = .blocked("目标路径不安全，已阻止操作。")
                continue
            }
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true,
                  values.isSymbolicLink != true else {
                results[folder.id] = .blocked("目标已不存在或不是真实目录。")
                continue
            }
            do {
                try backend.trashItem(at: url)
                results[folder.id] = .movedToTrash
            } catch {
                results[folder.id] = .failed("无法移到废纸篓，请检查权限或目标是否已变化。")
            }
        }
        outcomes.merge(results) { _, new in new }
        folders = latest.folders.filter { folder in
            !selectedIDs.contains(folder.id) || results[folder.id] != .movedToTrash
        }
        incomplete = latest.incomplete
        lastMessage = nil
        return results
    }

    private func safeURL(for relative: String) -> URL? {
        let components = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard !relative.hasPrefix("/"),
              !relative.utf8.contains(0),
              components.count == 3,
              components[0] == ".codex",
              components[1] == "generated_images",
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            return nil
        }
        let home = backend.homeDirectory.standardizedFileURL
        let url = home.appendingPathComponent(relative).standardizedFileURL
        let homePath = home.path.hasSuffix("/") ? String(home.path.dropLast()) : home.path
        guard url.path.hasPrefix(homePath + "/") else { return nil }
        let rootURL = home.appendingPathComponent(".codex/generated_images", isDirectory: true)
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
        return url
    }
}
