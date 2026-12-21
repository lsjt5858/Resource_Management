import AppKit
import Combine
import Foundation

struct CursorChatTarget: Identifiable, Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
        case globalState
        case workspaceState
        case searchIndex

        var label: String {
            switch self {
            case .globalState: return "全局聊天与登录状态数据库"
            case .workspaceState: return "工作区聊天数据库"
            case .searchIndex: return "对话搜索索引"
            }
        }
    }

    let id: String
    let label: String
    let relativePath: String
    let kind: Kind
    let fileBytes: UInt64
    let lastModified: Date?
}

enum CursorChatCleanupOutcome: Equatable, Sendable {
    case cleared
    case blocked(String)
    case failed(String)

    var title: String {
        switch self {
        case .cleared: return "已移到废纸篓"
        case .blocked(let reason): return "已阻止：\(reason)"
        case .failed(let reason): return "失败：\(reason)"
        }
    }
}

@MainActor
protocol CursorChatCleanupBackend: AnyObject {
    var homeDirectory: URL { get }
    func isCursorRunning() -> Bool
    func scanTargets() -> (targets: [CursorChatTarget], incomplete: [String])
    func trashItem(at url: URL) throws
}

@MainActor
final class ProcessCursorChatCleanupBackend: CursorChatCleanupBackend {
    typealias TrashHandler = (URL) throws -> Void

    let homeDirectory: URL
    private let runningCheck: () -> Bool
    private let trashHandler: TrashHandler
    private let fileManager = FileManager.default

    init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        isRunning: @escaping () -> Bool = ProcessCursorChatCleanupBackend.defaultIsRunning,
        trashItem: @escaping TrashHandler = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) {
        self.homeDirectory = home.standardizedFileURL
        self.runningCheck = isRunning
        self.trashHandler = trashItem
    }

    func isCursorRunning() -> Bool {
        runningCheck()
    }

    func scanTargets() -> (targets: [CursorChatTarget], incomplete: [String]) {
        var targets: [CursorChatTarget] = []
        var incomplete: [String] = []
        let cursorUser = homeDirectory.appendingPathComponent("Library/Application Support/Cursor/User", isDirectory: true)
        if !isRealDirectory(cursorUser) {
            if fileManager.fileExists(atPath: cursorUser.path) {
                incomplete.append("Cursor User 目录不是真实目录或为符号链接，未跟随")
            }
            return (targets, incomplete)
        }
        let globalStorage = cursorUser.appendingPathComponent("globalStorage", isDirectory: true)
        if isRealDirectory(globalStorage) {
            appendFile(
                relative: "Library/Application Support/Cursor/User/globalStorage/state.vscdb",
                label: "Cursor 全局聊天与登录状态数据库",
                kind: .globalState,
                into: &targets
            )
            appendFile(
                relative: "Library/Application Support/Cursor/User/globalStorage/conversation-search.db",
                label: "Cursor 对话搜索索引",
                kind: .searchIndex,
                into: &targets
            )
        }
        let workspaceStorage = cursorUser.appendingPathComponent("workspaceStorage", isDirectory: true)
        if isRealDirectory(workspaceStorage) {
            if let children = try? fileManager.contentsOfDirectory(at: workspaceStorage, includingPropertiesForKeys: nil) {
                for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    guard isRealDirectory(child) else {
                        if isSymbolicLink(child) {
                            incomplete.append("跳过符号链接：Cursor workspaceStorage/\(child.lastPathComponent)")
                        }
                        continue
                    }
                    let relative = "Library/Application Support/Cursor/User/workspaceStorage/\(child.lastPathComponent)/state.vscdb"
                    appendFile(
                        relative: relative,
                        label: "Cursor 工作区聊天数据库（\(child.lastPathComponent)）",
                        kind: .workspaceState,
                        into: &targets
                    )
                }
            } else {
                incomplete.append("无法读取 Cursor workspaceStorage")
            }
        }
        return (targets, incomplete)
    }

    func trashItem(at url: URL) throws {
        try trashHandler(url)
    }

    private func appendFile(
        relative: String,
        label: String,
        kind: CursorChatTarget.Kind,
        into targets: inout [CursorChatTarget]
    ) {
        let base = homeDirectory.appendingPathComponent(relative)
        let companions = [base.path, base.path + "-wal", base.path + "-shm", base.path + ".backup"]
        for (index, path) in companions.enumerated() {
            let url = URL(fileURLWithPath: path)
            guard !isSymbolicLink(url),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isRegularFile == true else { continue }
            let relativePath = index == 0 ? relative : relative + String(path.dropFirst(base.path.count))
            targets.append(
                CursorChatTarget(
                    id: relativePath,
                    label: index == 0 ? label : "\(label)（附属文件）",
                    relativePath: relativePath,
                    kind: kind,
                    fileBytes: UInt64(max(0, values.fileSize ?? 0)),
                    lastModified: values.contentModificationDate
                )
            )
        }
    }

    private func isSymbolicLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    }

    private func isRealDirectory(_ url: URL) -> Bool {
        guard !isSymbolicLink(url) else { return false }
        return (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    nonisolated private static func defaultIsRunning() -> Bool {
        let apps = NSWorkspace.shared.runningApplications
        if apps.contains(where: { $0.localizedName == "Cursor" || $0.bundleIdentifier == "com.todesktop.230313mzl4w4u92" }) {
            return true
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-x", "Cursor"]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
        } catch {
            return false
        }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}

/// F129 · Cursor 聊天记录清理与退出登录真实控制器。
///
/// 固定处理 Cursor 全局状态数据库、工作区状态数据库与对话搜索索引（含附属文件）：
/// - 必须先退出 Cursor；确认后把这些数据库移到废纸篓，下次打开 Cursor 会重建；
/// - 不删除项目文件，不读取对话内容；路径穿越、符号链接逃逸与未确认一律阻止。
@MainActor
final class CursorChatCleanupController: ObservableObject {
    static let shared = CursorChatCleanupController()

    @Published private(set) var targets: [CursorChatTarget] = []
    @Published private(set) var incomplete: [String] = []
    @Published private(set) var isCursorRunning = false
    @Published private(set) var outcomes: [String: CursorChatCleanupOutcome] = [:]
    @Published private(set) var lastMessage: String?

    private let backend: CursorChatCleanupBackend

    init(backend: CursorChatCleanupBackend = ProcessCursorChatCleanupBackend()) {
        self.backend = backend
    }

    func refresh() {
        isCursorRunning = backend.isCursorRunning()
        let result = backend.scanTargets()
        targets = result.targets
        incomplete = result.incomplete
        outcomes = [:]
        lastMessage = nil
    }

    @discardableResult
    func execute(selectedIDs: Set<String>, confirmed: Bool) -> [String: CursorChatCleanupOutcome] {
        guard confirmed else {
            let blocked: [String: CursorChatCleanupOutcome] = Dictionary(
                uniqueKeysWithValues: selectedIDs.map { ($0, .blocked("尚未确认清理 Cursor 聊天记录。")) }
            )
            outcomes.merge(blocked) { _, new in new }
            return blocked
        }
        guard !backend.isCursorRunning() else {
            let blocked: [String: CursorChatCleanupOutcome] = Dictionary(
                uniqueKeysWithValues: selectedIDs.map { ($0, .blocked("请先退出 Cursor 再清理聊天记录。")) }
            )
            outcomes.merge(blocked) { _, new in new }
            return blocked
        }
        let selected = targets.filter { selectedIDs.contains($0.id) }
        let knownIDs = Set(selected.map(\.id))
        var results: [String: CursorChatCleanupOutcome] = [:]
        for id in selectedIDs where !knownIDs.contains(id) {
            results[id] = .blocked("候选已变化，请重新扫描。")
        }
        for target in selected {
            guard let url = safeURL(for: target.relativePath) else {
                results[target.id] = .blocked("目标路径不安全，已阻止操作。")
                continue
            }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true else {
                results[target.id] = .blocked("目标已不存在或不是普通文件。")
                continue
            }
            do {
                try backend.trashItem(at: url)
                results[target.id] = .cleared
            } catch {
                results[target.id] = .failed("无法移到废纸篓，请检查权限或目标是否已变化。")
            }
        }
        outcomes.merge(results) { _, new in new }
        let cleared = results.filter { $0.value == .cleared }.map(\.key)
        targets.removeAll { cleared.contains($0.id) }
        lastMessage = cleared.isEmpty ? nil : "已清理所选 Cursor 聊天数据库；下次打开 Cursor 会重建数据库并需要重新登录。"
        return results
    }

    private func safeURL(for relative: String) -> URL? {
        let components = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard !relative.hasPrefix("/"),
              !relative.utf8.contains(0),
              !components.isEmpty,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              relative.hasPrefix("Library/Application Support/Cursor/User/") else {
            return nil
        }
        let allowedRoots = [
            "Library/Application Support/Cursor/User/globalStorage",
            "Library/Application Support/Cursor/User/workspaceStorage"
        ]
        guard allowedRoots.contains(where: { relative.hasPrefix($0 + "/") }) else { return nil }
        let home = backend.homeDirectory.standardizedFileURL
        let url = home.appendingPathComponent(relative).standardizedFileURL
        let homePath = home.path.hasSuffix("/") ? String(home.path.dropLast()) : home.path
        guard url.path.hasPrefix(homePath + "/") else { return nil }
        let rootPath = allowedRoots.first(where: { relative.hasPrefix($0 + "/") })!
        let rootURL = home.appendingPathComponent(rootPath, isDirectory: true)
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
