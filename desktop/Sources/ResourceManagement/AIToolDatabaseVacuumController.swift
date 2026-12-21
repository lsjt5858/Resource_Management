import AppKit
import Combine
import Foundation

enum AIToolDatabaseTool: String, Equatable, Sendable {
    case cursor
    case codex

    var label: String {
        switch self {
        case .cursor: return "Cursor"
        case .codex: return "Codex"
        }
    }
}

struct AIToolDatabaseEntry: Identifiable, Equatable, Sendable {
    enum State: Equatable, Sendable {
        case ready
        case healthy
        case notSQLite
        case unreadable(String)

        var label: String {
            switch self {
            case .ready: return "可压缩"
            case .healthy: return "已较紧凑"
            case .notSQLite: return "不是可识别的 SQLite 数据库"
            case .unreadable(let reason): return "无法读取：\(reason)"
            }
        }
    }

    let id: String
    let tool: AIToolDatabaseTool
    let label: String
    let relativePath: String
    let fileBytes: UInt64
    let pageCount: UInt32
    let freelistCount: UInt32
    let freeBytes: UInt64
    let state: State

    var canVacuum: Bool { state == .ready }
}

enum AIToolDatabaseVacuumOutcome: Equatable, Sendable {
    case completed(backupPath: String)
    case blocked(String)
    case failed(String)

    var title: String {
        switch self {
        case .completed(let backupPath): return "已完成压缩，恢复副本：\(backupPath)"
        case .blocked(let reason): return "已阻止：\(reason)"
        case .failed(let reason): return "失败：\(reason)"
        }
    }
}

enum AIToolDatabaseVacuumBackendResult: Equatable, Sendable {
    case completed(backupURL: URL)
    case failed(String)
}

@MainActor
protocol AIToolDatabaseVacuumBackend: AnyObject {
    var homeDirectory: URL { get }
    func inspect() -> [AIToolDatabaseEntry]
    func isRunning(_ tool: AIToolDatabaseTool) -> Bool
    func vacuum(database: URL, backupDirectory: URL) -> AIToolDatabaseVacuumBackendResult
}

@MainActor
final class ProcessAIToolDatabaseVacuumBackend: AIToolDatabaseVacuumBackend {
    let homeDirectory: URL
    private let runner: (URL, [String]) -> (status: Int32, stderr: String)?
    private let runningCheck: (AIToolDatabaseTool) -> Bool
    private let fileManager = FileManager.default

    init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        runner: @escaping (URL, [String]) -> (status: Int32, stderr: String)? = ProcessAIToolDatabaseVacuumBackend.defaultRunner,
        isRunning: @escaping (AIToolDatabaseTool) -> Bool = ProcessAIToolDatabaseVacuumBackend.defaultIsRunning
    ) {
        self.homeDirectory = home.standardizedFileURL
        self.runner = runner
        self.runningCheck = isRunning
    }

    func inspect() -> [AIToolDatabaseEntry] {
        var entries: [AIToolDatabaseEntry] = []
        let cursorRelative = "Library/Application Support/Cursor/User/globalStorage/state.vscdb"
        if let entry = inspectEntry(
            id: "cursor.global",
            tool: .cursor,
            label: "Cursor 全局状态数据库",
            relativePath: cursorRelative
        ) {
            entries.append(entry)
        }
        let codexDirectory = homeDirectory.appendingPathComponent(".codex", isDirectory: true)
        if let names = try? fileManager.contentsOfDirectory(atPath: codexDirectory.path) {
            for name in names.sorted() where name.hasPrefix("state_") && name.hasSuffix(".sqlite") {
                let relative = ".codex/\(name)"
                if let entry = inspectEntry(
                    id: "codex.\(name)",
                    tool: .codex,
                    label: "Codex 状态数据库（\(name)）",
                    relativePath: relative
                ) {
                    entries.append(entry)
                }
            }
        }
        return entries
    }

    func isRunning(_ tool: AIToolDatabaseTool) -> Bool {
        runningCheck(tool)
    }

    func vacuum(database: URL, backupDirectory: URL) -> AIToolDatabaseVacuumBackendResult {
        do {
            try fileManager.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        } catch {
            return .failed("无法创建恢复副本目录，未执行压缩。")
        }
        let backupName = "\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8))-\(database.lastPathComponent).bak"
        let backupURL = backupDirectory.appendingPathComponent(backupName)
        let backupSQL = "VACUUM INTO '\(escapeSQLString(backupURL.path))';"
        guard let backup = runner(URL(fileURLWithPath: "/usr/bin/sqlite3"), [database.path, backupSQL]),
              backup.status == 0,
              fileManager.fileExists(atPath: backupURL.path) else {
            return .failed("创建恢复副本失败，未执行压缩。")
        }
        guard let vacuum = runner(URL(fileURLWithPath: "/usr/bin/sqlite3"), [database.path, "VACUUM;"]),
              vacuum.status == 0 else {
            return .failed("压缩数据库失败，已保留恢复副本。")
        }
        return .completed(backupURL: backupURL)
    }

    private func inspectEntry(
        id: String,
        tool: AIToolDatabaseTool,
        label: String,
        relativePath: String
    ) -> AIToolDatabaseEntry? {
        let url = homeDirectory.appendingPathComponent(relativePath)
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              let type = attributes[.type] as? FileAttributeType,
              type == .typeRegular else {
            return nil
        }
        if let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]),
           values.isSymbolicLink == true {
            return nil
        }
        let fileBytes = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return AIToolDatabaseEntry(
                id: id, tool: tool, label: label, relativePath: relativePath,
                fileBytes: fileBytes, pageCount: 0, freelistCount: 0, freeBytes: 0,
                state: .unreadable("无法打开数据库")
            )
        }
        defer { try? handle.close() }
        let header = (try? handle.read(upToCount: 100)) ?? Data()
        guard header.count >= 100, header.prefix(16) == Data("SQLite format 3\0".utf8) else {
            return AIToolDatabaseEntry(
                id: id, tool: tool, label: label, relativePath: relativePath,
                fileBytes: fileBytes, pageCount: 0, freelistCount: 0, freeBytes: 0,
                state: .notSQLite
            )
        }
        let rawPageSize = (UInt16(header[16]) << 8) | UInt16(header[17])
        let pageSize: UInt64 = rawPageSize == 1 ? 65536 : UInt64(max(1, rawPageSize))
        let pageCount = readUInt32BE(header, at: 28)
        let freelistCount = readUInt32BE(header, at: 36)
        let freeBytes = UInt64(freelistCount) * pageSize
        return AIToolDatabaseEntry(
            id: id,
            tool: tool,
            label: label,
            relativePath: relativePath,
            fileBytes: fileBytes,
            pageCount: pageCount,
            freelistCount: freelistCount,
            freeBytes: freeBytes,
            state: freelistCount > 0 ? .ready : .healthy
        )
    }

    private func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        guard data.count >= offset + 4 else { return 0 }
        return (UInt32(data[offset]) << 24)
            | (UInt32(data[offset + 1]) << 16)
            | (UInt32(data[offset + 2]) << 8)
            | UInt32(data[offset + 3])
    }

    private func escapeSQLString(_ value: String) -> String {
        value.replacingOccurrences(of: "'", with: "''")
    }

    nonisolated private static func defaultRunner(_ executable: URL, _ arguments: [String]) -> (status: Int32, stderr: String)? {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let errPipe = Pipe()
        process.standardOutput = Pipe()
        process.standardError = errPipe
        do {
            try process.run()
        } catch {
            return nil
        }
        process.waitUntilExit()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        return (process.terminationStatus, String(data: errData, encoding: .utf8) ?? "")
    }

    nonisolated private static func defaultIsRunning(_ tool: AIToolDatabaseTool) -> Bool {
        let apps = NSWorkspace.shared.runningApplications
        switch tool {
        case .cursor:
            if apps.contains(where: { $0.localizedName == "Cursor" || $0.bundleIdentifier == "com.todesktop.230313mzl4w4u92" }) {
                return true
            }
            return processRunning(named: "Cursor")
        case .codex:
            if apps.contains(where: { $0.localizedName == "Codex" || $0.bundleIdentifier == "com.openai.codex" }) {
                return true
            }
            return processRunning(named: "codex")
        }
    }

    nonisolated private static func processRunning(named name: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-x", name]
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

/// F128 · 工具数据库压缩真实控制器。
///
/// 只处理固定工具数据库（Cursor 全局状态数据库、Codex `state_*.sqlite`）：
/// - 只读检查页数与空闲页，只有存在空闲页的数据库才可压缩；
/// - 压缩前确认工具未运行、路径位于家目录固定位置且为普通文件；
/// - 先通过 `VACUUM INTO` 创建恢复副本，再执行 `VACUUM`；不删除任何对话。
@MainActor
final class AIToolDatabaseVacuumController: ObservableObject {
    static let shared = AIToolDatabaseVacuumController()

    @Published private(set) var entries: [AIToolDatabaseEntry] = []
    @Published private(set) var outcomes: [String: AIToolDatabaseVacuumOutcome] = [:]
    @Published private(set) var lastMessage: String?

    private let backend: AIToolDatabaseVacuumBackend

    init(backend: AIToolDatabaseVacuumBackend = ProcessAIToolDatabaseVacuumBackend()) {
        self.backend = backend
    }

    var backupDirectory: URL {
        backend.homeDirectory
            .appendingPathComponent("Library/Application Support/ResourceManagement/Backups/AIToolDatabases", isDirectory: true)
    }

    func refresh() {
        entries = backend.inspect()
        outcomes = [:]
        lastMessage = nil
    }

    @discardableResult
    func vacuum(id: String, confirmed: Bool) -> AIToolDatabaseVacuumOutcome {
        guard confirmed else {
            let outcome = AIToolDatabaseVacuumOutcome.blocked("尚未确认压缩数据库。")
            outcomes[id] = outcome
            return outcome
        }
        guard let entry = entries.first(where: { $0.id == id }) else {
            let outcome = AIToolDatabaseVacuumOutcome.blocked("数据库已变化，请重新检查。")
            outcomes[id] = outcome
            return outcome
        }
        guard entry.canVacuum else {
            let outcome = AIToolDatabaseVacuumOutcome.blocked(entry.state == .healthy ? "数据库已较紧凑，无需压缩。" : "该数据库当前不可压缩。")
            outcomes[id] = outcome
            return outcome
        }
        guard let url = safeURL(for: entry.relativePath) else {
            let outcome = AIToolDatabaseVacuumOutcome.blocked("数据库路径不安全，已阻止操作。")
            outcomes[id] = outcome
            return outcome
        }
        if let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]),
           values.isSymbolicLink == true {
            let outcome = AIToolDatabaseVacuumOutcome.blocked("数据库文件是符号链接，已阻止操作。")
            outcomes[id] = outcome
            return outcome
        }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let type = attributes[.type] as? FileAttributeType,
              type == .typeRegular else {
            let outcome = AIToolDatabaseVacuumOutcome.blocked("数据库文件不存在或不是普通文件。")
            outcomes[id] = outcome
            return outcome
        }
        guard !backend.isRunning(entry.tool) else {
            let outcome = AIToolDatabaseVacuumOutcome.blocked("请先退出 \(entry.tool.label) 再压缩数据库。")
            outcomes[id] = outcome
            return outcome
        }
        let result = backend.vacuum(database: url, backupDirectory: backupDirectory)
        let outcome: AIToolDatabaseVacuumOutcome
        switch result {
        case .completed(let backupURL):
            outcome = .completed(backupPath: backupURL.path)
            lastMessage = "已压缩 \(entry.label)，恢复副本已保存。"
        case .failed(let reason):
            outcome = .failed(reason)
            lastMessage = reason
        }
        outcomes[id] = outcome
        entries = backend.inspect()
        return outcome
    }

    private func safeURL(for relative: String) -> URL? {
        let components = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard !relative.isEmpty,
              !relative.hasPrefix("/"),
              !relative.utf8.contains(0),
              !components.isEmpty,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            return nil
        }
        let home = backend.homeDirectory.standardizedFileURL
        let url = home.appendingPathComponent(relative).standardizedFileURL
        let homePath = home.path.hasSuffix("/") ? String(home.path.dropLast()) : home.path
        guard url.path.hasPrefix(homePath + "/") else { return nil }
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let homeResolved = home.resolvingSymlinksInPath().standardizedFileURL
        guard parent.path == homeResolved.path || parent.path.hasPrefix(homeResolved.path + "/") else {
            return nil
        }
        return url
    }
}
