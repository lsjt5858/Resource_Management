import AppKit
import Combine
import Foundation

struct ToolDatabaseConversation: Identifiable, Equatable, Sendable {
    let id: String
    let updatedAt: Date?
    let rolloutPath: String?
}

enum ToolDatabaseConversationOutcome: Equatable, Sendable {
    case cleared(backupPath: String)
    case blocked(String)
    case failed(String)

    var title: String {
        switch self {
        case .cleared(let backupPath): return "已清理，恢复副本：\(backupPath)"
        case .blocked(let reason): return "已阻止：\(reason)"
        case .failed(let reason): return "失败：\(reason)"
        }
    }
}

enum ToolDatabaseCleanupBackendResult: Equatable, Sendable {
    case completed(backupURL: URL)
    case failed(String)
}

@MainActor
protocol ToolDatabaseConversationCleanupBackend: AnyObject {
    var homeDirectory: URL { get }
    func isCodexRunning() -> Bool
    func scanOldConversations(days: Int, now: Date) -> (candidates: [ToolDatabaseConversation], incomplete: [String])
    func cleanup(ids: Set<String>, backupDirectory: URL) -> ToolDatabaseCleanupBackendResult
}

@MainActor
final class ProcessToolDatabaseConversationCleanupBackend: ToolDatabaseConversationCleanupBackend {
    typealias Runner = (_ executable: String, _ arguments: [String]) -> (status: Int32, stdout: String, stderr: String)?
    typealias RunningCheck = () -> Bool

    let homeDirectory: URL
    private let runner: Runner
    private let runningCheck: RunningCheck
    private let fileManager = FileManager.default

    init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        runner: @escaping Runner = ProcessToolDatabaseConversationCleanupBackend.defaultRunner,
        isRunning: @escaping RunningCheck = ProcessToolDatabaseConversationCleanupBackend.defaultIsRunning
    ) {
        self.homeDirectory = home.standardizedFileURL
        self.runner = runner
        self.runningCheck = isRunning
    }

    func isCodexRunning() -> Bool {
        runningCheck()
    }

    func scanOldConversations(days: Int, now: Date) -> (candidates: [ToolDatabaseConversation], incomplete: [String]) {
        guard let database = newestStateDatabase() else {
            return ([], [])
        }
        let sql = "SELECT id, CAST(updated_at AS TEXT), COALESCE(rollout_path, '') FROM threads;"
        guard let result = runner("/usr/bin/sqlite3", ["-readonly", "-separator", "\t", database.path, sql]),
              result.status == 0 else {
            return ([], ["无法读取 Codex 线程数据库"])
        }
        let threshold = Double(max(0, days)) * 86_400
        var candidates: [ToolDatabaseConversation] = []
        var incomplete: [String] = []
        for line in result.stdout.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count >= 2 else { continue }
            let id = String(parts[0])
            guard !id.isEmpty else { continue }
            let rawDate = String(parts[1])
            let rolloutPath = parts.count > 2 ? String(parts[2]) : nil
            guard let updated = parseDate(rawDate) else {
                if !incomplete.contains("部分对话缺少可识别的更新时间，未列为候选") {
                    incomplete.append("部分对话缺少可识别的更新时间，未列为候选")
                }
                continue
            }
            guard now.timeIntervalSince(updated) >= threshold else { continue }
            candidates.append(
                ToolDatabaseConversation(
                    id: id,
                    updatedAt: updated,
                    rolloutPath: rolloutPath?.isEmpty == true ? nil : rolloutPath
                )
            )
        }
        candidates.sort { lhs, rhs in
            let l = lhs.updatedAt ?? .distantPast
            let r = rhs.updatedAt ?? .distantPast
            if l == r { return lhs.id < rhs.id }
            return l < r
        }
        return (candidates, incomplete)
    }

    func cleanup(ids: Set<String>, backupDirectory: URL) -> ToolDatabaseCleanupBackendResult {
        guard !ids.isEmpty else { return .failed("未选择任何对话。") }
        guard let database = newestStateDatabase() else {
            return .failed("未发现可清理的 Codex 状态数据库。")
        }
        for id in ids {
            guard isValidIdentifier(id) else {
                return .failed("对话标识无效，未执行清理。")
            }
        }
        do {
            try fileManager.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        } catch {
            return .failed("无法创建恢复副本目录，未执行清理。")
        }
        let backupName = "\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8))-\(database.lastPathComponent).bak"
        let backupURL = backupDirectory.appendingPathComponent(backupName)
        let backupSQL = "VACUUM INTO '\(escapeSQL(backupURL.path))';"
        guard let backup = runner("/usr/bin/sqlite3", [database.path, backupSQL]),
              backup.status == 0,
              fileManager.fileExists(atPath: backupURL.path) else {
            return .failed("创建恢复副本失败，未执行清理。")
        }
        let list = ids.sorted().map { "'\(escapeSQL($0))'" }.joined(separator: ",")
        let deleteSQL = "DELETE FROM threads WHERE id IN (\(list));"
        guard let deleted = runner("/usr/bin/sqlite3", [database.path, deleteSQL]),
              deleted.status == 0 else {
            return .failed("清理数据库对话失败，已保留恢复副本。")
        }
        return .completed(backupURL: backupURL)
    }

    private func newestStateDatabase() -> URL? {
        let codex = homeDirectory.appendingPathComponent(".codex", isDirectory: true)
        guard let names = try? fileManager.contentsOfDirectory(atPath: codex.path) else { return nil }
        var best: (number: Int, name: String)?
        for name in names where name.hasPrefix("state_") && name.hasSuffix(".sqlite") {
            let middle = name.dropFirst("state_".count).dropLast(".sqlite".count)
            guard let number = Int(middle), let bestValue = best else {
                if let number = Int(middle) { best = (number, name) }
                continue
            }
            if number > bestValue.number { best = (number, name) }
        }
        guard let chosen = best else { return nil }
        let url = codex.appendingPathComponent(chosen.name)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true,
              values.isSymbolicLink != true else { return nil }
        return url
    }

    private func parseDate(_ raw: String) -> Date? {
        if let seconds = Double(raw), seconds.isFinite, seconds > 0 {
            return Date(timeIntervalSince1970: seconds)
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: raw) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: raw)
    }

    private func isValidIdentifier(_ id: String) -> Bool {
        !id.isEmpty && id.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_" || scalar == ".")
        }
    }

    private func escapeSQL(_ value: String) -> String {
        value.replacingOccurrences(of: "'", with: "''")
    }

    nonisolated private static func defaultRunner(_ executable: String, _ arguments: [String]) -> (status: Int32, stdout: String, stderr: String)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        do {
            try process.run()
        } catch {
            return nil
        }
        process.waitUntilExit()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        return (
            process.terminationStatus,
            String(data: outData, encoding: .utf8) ?? "",
            String(data: errData, encoding: .utf8) ?? ""
        )
    }

    nonisolated private static func defaultIsRunning() -> Bool {
        let apps = NSWorkspace.shared.runningApplications
        if apps.contains(where: { $0.localizedName == "Codex" || $0.bundleIdentifier == "com.openai.codex" }) {
            return true
        }
        for name in ["codex", "Codex"] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
            process.arguments = ["-x", name]
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            if let _ = try? process.run() {
                process.waitUntilExit()
                if process.terminationStatus == 0 { return true }
            }
        }
        return false
    }
}

/// F130 · 工具数据库中的旧聊天记录清理控制器。
///
/// 只处理 Codex 最新 `~/.codex/state_*.sqlite` 的 `threads` 表：按保留期列出旧对话，
/// 确认且 Codex 未运行后，先用 `VACUUM INTO` 创建恢复副本，再按 ID 删除数据库记录；
/// 不删除 rollout 文件或项目文件；路径、标识、运行中与未确认均校验阻止。
@MainActor
final class ToolDatabaseConversationCleanupController: ObservableObject {
    static let shared = ToolDatabaseConversationCleanupController()

    @Published private(set) var candidates: [ToolDatabaseConversation] = []
    @Published private(set) var incomplete: [String] = []
    @Published private(set) var isCodexRunning = false
    @Published private(set) var outcomes: [String: ToolDatabaseConversationOutcome] = [:]
    @Published private(set) var lastMessage: String?

    private let backend: ToolDatabaseConversationCleanupBackend

    init(backend: ToolDatabaseConversationCleanupBackend = ProcessToolDatabaseConversationCleanupBackend()) {
        self.backend = backend
    }

    var backupDirectory: URL {
        backend.homeDirectory
            .appendingPathComponent("Library/Application Support/ResourceManagement/Backups/ToolDatabaseConversations", isDirectory: true)
    }

    func scan(days: Int, now: Date = Date()) {
        isCodexRunning = backend.isCodexRunning()
        let result = backend.scanOldConversations(days: days, now: now)
        candidates = result.candidates
        incomplete = result.incomplete
        outcomes = [:]
        lastMessage = nil
    }

    @discardableResult
    func execute(selectedIDs: Set<String>, confirmed: Bool) -> [String: ToolDatabaseConversationOutcome] {
        guard confirmed else {
            let blocked: [String: ToolDatabaseConversationOutcome] = Dictionary(
                uniqueKeysWithValues: selectedIDs.map { ($0, .blocked("尚未确认清理数据库对话。")) }
            )
            outcomes.merge(blocked) { _, new in new }
            return blocked
        }
        guard !selectedIDs.isEmpty else {
            lastMessage = "未选择任何对话。"
            return [:]
        }
        guard !backend.isCodexRunning() else {
            let blocked: [String: ToolDatabaseConversationOutcome] = Dictionary(
                uniqueKeysWithValues: selectedIDs.map { ($0, .blocked("请先退出 Codex 再清理数据库对话。")) }
            )
            outcomes.merge(blocked) { _, new in new }
            return blocked
        }
        let knownIDs = Set(candidates.map(\.id))
        var results: [String: ToolDatabaseConversationOutcome] = [:]
        for id in selectedIDs where !knownIDs.contains(id) {
            results[id] = .blocked("候选已变化，请重新扫描。")
        }
        let validIDs = selectedIDs.intersection(knownIDs)
        if !validIDs.isEmpty {
            switch backend.cleanup(ids: validIDs, backupDirectory: backupDirectory) {
            case .completed(let backupURL):
                for id in validIDs {
                    results[id] = .cleared(backupPath: backupURL.path)
                }
                candidates.removeAll { validIDs.contains($0.id) }
                lastMessage = "已清理 \(validIDs.count) 条旧对话记录，恢复副本已保存。"
            case .failed(let reason):
                for id in validIDs {
                    results[id] = .failed(reason)
                }
                lastMessage = reason
            }
        }
        outcomes.merge(results) { _, new in new }
        return results
    }
}
