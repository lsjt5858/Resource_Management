import Combine
import Foundation

struct CodexProjectFolder: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let relativePath: String
    let lastModified: Date?
    let logicalBytes: UInt64?
    let isPartial: Bool
}

enum CodexProjectCleanupOutcome: Equatable, Sendable {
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
protocol CodexProjectCleanupBackend: AnyObject {
    var homeDirectory: URL { get }
    func scan() -> (folders: [CodexProjectFolder], incomplete: [String])
    func trashItem(at url: URL) throws
}

@MainActor
final class ProcessCodexProjectCleanupBackend: CodexProjectCleanupBackend {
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

    func scan() -> (folders: [CodexProjectFolder], incomplete: [String]) {
        var folders: [CodexProjectFolder] = []
        var incomplete: [String] = []
        let root = homeDirectory.appendingPathComponent("Documents/Codex", isDirectory: true)
        guard isRealDirectory(root) else {
            if fileManager.fileExists(atPath: root.path) {
                incomplete.append("Documents/Codex 不是真实目录或为符号链接，未跟随")
            }
            return (folders, incomplete)
        }
        guard let dateDirs = try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else {
            incomplete.append("无法读取 Documents/Codex")
            return (folders, incomplete)
        }
        for dateDir in dateDirs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard isRealDirectory(dateDir) else {
                if isSymbolicLink(dateDir) { incomplete.append("跳过符号链接：Documents/Codex/\(dateDir.lastPathComponent)") }
                continue
            }
            guard let children = try? fileManager.contentsOfDirectory(at: dateDir, includingPropertiesForKeys: nil) else {
                incomplete.append("无法读取 Documents/Codex/\(dateDir.lastPathComponent)")
                continue
            }
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                guard isRealDirectory(child) else {
                    if isSymbolicLink(child) {
                        incomplete.append("跳过符号链接：Documents/Codex/\(dateDir.lastPathComponent)/\(child.lastPathComponent)")
                    }
                    continue
                }
                let relative = "Documents/Codex/\(dateDir.lastPathComponent)/\(child.lastPathComponent)"
                let measured = measure(child)
                folders.append(
                    CodexProjectFolder(
                        id: relative,
                        name: child.lastPathComponent,
                        relativePath: relative,
                        lastModified: measured.lastModified,
                        logicalBytes: measured.bytes,
                        isPartial: measured.isPartial
                    )
                )
            }
        }
        return (folders, incomplete)
    }

    func trashItem(at url: URL) throws {
        try trashHandler(url)
    }

    private func isSymbolicLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    }

    private func isRealDirectory(_ url: URL) -> Bool {
        guard !isSymbolicLink(url) else { return false }
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey]),
              values.isDirectory == true else { return false }
        return true
    }

    private func measure(_ directory: URL) -> (bytes: UInt64?, lastModified: Date?, isPartial: Bool) {
        let directoryModified = (try? directory.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .isSymbolicLinkKey],
            options: [],
            errorHandler: { _, _ in false }
        ) else {
            return (nil, directoryModified, true)
        }
        var bytes: UInt64 = 0
        var latest = directoryModified
        var partial = false
        var count = 0
        while let url = enumerator.nextObject() as? URL {
            count += 1
            if count > 2_000 {
                partial = true
                break
            }
            if isSymbolicLink(url) {
                partial = true
                enumerator.skipDescendants()
                continue
            }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isRegularFile == true else { continue }
            bytes &+= UInt64(max(0, values.fileSize ?? 0))
            if let modified = values.contentModificationDate, latest == nil || modified > latest! {
                latest = modified
            }
        }
        return (bytes, latest, partial)
    }
}

/// F125 · Codex 项目文件夹清理真实控制器。
///
/// 只扫描 `~/Documents/Codex/<日期>/<对话或项目>/` 两级目录，不读取文件内容；
/// 确认后把所选文件夹移到废纸篓；路径穿越、符号链接逃逸与未确认一律阻止。
@MainActor
final class CodexProjectCleanupController: ObservableObject {
    static let shared = CodexProjectCleanupController()

    @Published private(set) var folders: [CodexProjectFolder] = []
    @Published private(set) var incomplete: [String] = []
    @Published private(set) var outcomes: [String: CodexProjectCleanupOutcome] = [:]
    @Published private(set) var lastMessage: String?

    private let backend: CodexProjectCleanupBackend

    init(backend: CodexProjectCleanupBackend = ProcessCodexProjectCleanupBackend()) {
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
    func execute(selectedIDs: Set<String>, confirmed: Bool) -> [String: CodexProjectCleanupOutcome] {
        guard confirmed else {
            let blocked: [String: CodexProjectCleanupOutcome] = Dictionary(
                uniqueKeysWithValues: selectedIDs.map { ($0, .blocked("尚未确认移到废纸篓。")) }
            )
            outcomes.merge(blocked) { _, new in new }
            return blocked
        }
        let selected = folders.filter { selectedIDs.contains($0.id) }
        let knownIDs = Set(selected.map(\.id))
        var results: [String: CodexProjectCleanupOutcome] = [:]
        for id in selectedIDs where !knownIDs.contains(id) {
            results[id] = .blocked("候选已变化，请重新扫描。")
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
        let moved = results.filter { $0.value == .movedToTrash }.map(\.key)
        folders.removeAll { moved.contains($0.id) }
        lastMessage = nil
        return results
    }

    private func safeURL(for relative: String) -> URL? {
        let components = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard !relative.hasPrefix("/"),
              !relative.utf8.contains(0),
              components.count == 4,
              components[0] == "Documents",
              components[1] == "Codex",
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            return nil
        }
        let home = backend.homeDirectory.standardizedFileURL
        let url = home.appendingPathComponent(relative).standardizedFileURL
        let homePath = home.path.hasSuffix("/") ? String(home.path.dropLast()) : home.path
        guard url.path.hasPrefix(homePath + "/") else { return nil }
        let rootURL = home.appendingPathComponent("Documents/Codex", isDirectory: true)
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
