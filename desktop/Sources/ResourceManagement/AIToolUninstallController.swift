import AppKit
import Combine
import Foundation

enum AIToolUninstallTool: String, CaseIterable, Equatable, Sendable {
    case claudeDesktop
    case codex
    case cursor
    case ollama

    var label: String {
        switch self {
        case .claudeDesktop: return "Claude Desktop"
        case .codex: return "Codex"
        case .cursor: return "Cursor"
        case .ollama: return "Ollama"
        }
    }

    var appName: String {
        switch self {
        case .claudeDesktop: return "Claude"
        case .codex: return "Codex"
        case .cursor: return "Cursor"
        case .ollama: return "Ollama"
        }
    }

    var bundleID: String? {
        switch self {
        case .claudeDesktop: return "com.anthropic.claudefordesktop"
        case .codex: return "com.openai.codex"
        case .cursor: return "com.todesktop.230313mzl4w4u92"
        case .ollama: return nil
        }
    }
}

struct AIToolDataTarget: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let isShared: Bool
}

struct AIToolInstallation: Identifiable, Equatable, Sendable {
    let tool: AIToolUninstallTool
    let appPath: String
    var id: String { tool.rawValue }
}

enum AIToolUninstallOutcome: Equatable, Sendable {
    case uninstalled(removedData: Bool)
    case blocked(String)
    case failed(String)

    var title: String {
        switch self {
        case .uninstalled(let removedData):
            return removedData ? "已卸载应用并移除所选数据" : "已卸载应用（保留数据）"
        case .blocked(let reason): return "已阻止：\(reason)"
        case .failed(let reason): return "失败：\(reason)"
        }
    }
}

@MainActor
protocol AIToolUninstallBackend: AnyObject {
    var homeDirectory: URL { get }
    var allowedAppRoots: [URL] { get }
    func installedTools() -> [AIToolInstallation]
    func isRunning(_ tool: AIToolUninstallTool) -> Bool
    func trashItem(at url: URL) throws
}

@MainActor
final class ProcessAIToolUninstallBackend: AIToolUninstallBackend {
    typealias TrashHandler = (URL) throws -> Void

    let homeDirectory: URL
    let allowedAppRoots: [URL]
    private let runningCheck: (AIToolUninstallTool) -> Bool
    private let trashHandler: TrashHandler
    private let fileManager = FileManager.default

    init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        allowedAppRoots: [URL]? = nil,
        isRunning: @escaping (AIToolUninstallTool) -> Bool = ProcessAIToolUninstallBackend.defaultIsRunning,
        trashItem: @escaping TrashHandler = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) {
        let standardizedHome = home.standardizedFileURL
        self.homeDirectory = standardizedHome
        self.allowedAppRoots = (allowedAppRoots ?? [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            standardizedHome.appendingPathComponent("Applications", isDirectory: true)
        ]).map { $0.standardizedFileURL }
        self.runningCheck = isRunning
        self.trashHandler = trashItem
    }

    func installedTools() -> [AIToolInstallation] {
        var result: [AIToolInstallation] = []
        for tool in AIToolUninstallTool.allCases {
            for root in allowedAppRoots {
                let url = root.appendingPathComponent("\(tool.appName).app", isDirectory: true)
                guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
                      let type = attributes[.type] as? FileAttributeType,
                      type == .typeDirectory else { continue }
                if let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]),
                   values.isSymbolicLink == true { continue }
                result.append(AIToolInstallation(tool: tool, appPath: url.standardizedFileURL.path))
                break
            }
        }
        return result
    }

    func isRunning(_ tool: AIToolUninstallTool) -> Bool {
        runningCheck(tool)
    }

    func trashItem(at url: URL) throws {
        try trashHandler(url)
    }

    nonisolated private static func defaultIsRunning(_ tool: AIToolUninstallTool) -> Bool {
        let apps = NSWorkspace.shared.runningApplications
        if apps.contains(where: { app in
            if let bundleID = tool.bundleID, app.bundleIdentifier == bundleID { return true }
            return app.localizedName == tool.appName
        }) {
            return true
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-x", tool.appName]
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

/// F158 · 闲置 AI 工具卸载真实控制器。
///
/// - 固定识别 Claude Desktop、Codex、Cursor、Ollama 的已安装应用；
/// - 由用户选择是否仅卸载程序（保留数据），或连同所选独有/共用数据一起移到废纸篓；
/// - 只允许家目录内固定数据目标与允许应用目录内的 `.app` 包；
/// - 运行中的应用、未确认、系统路径、符号链接逃逸与数据移除失败时保留应用程序。
@MainActor
final class AIToolUninstallController: ObservableObject {
    static let shared = AIToolUninstallController()

    @Published private(set) var installations: [AIToolInstallation] = []
    @Published private(set) var selectedDataTargets: [String: Set<String>] = [:]
    @Published private(set) var confirmedToolIDs: Set<String> = []
    @Published private(set) var runningToolIDs: Set<String> = []
    @Published private(set) var outcomes: [String: AIToolUninstallOutcome] = [:]
    @Published private(set) var lastMessage: String?

    private let backend: AIToolUninstallBackend

    init(backend: AIToolUninstallBackend = ProcessAIToolUninstallBackend()) {
        self.backend = backend
    }

    static func dataTargets(for tool: AIToolUninstallTool) -> [AIToolDataTarget] {
        switch tool {
        case .claudeDesktop:
            return [
                AIToolDataTarget(id: "Library/Application Support/Claude", label: "Claude 应用数据", isShared: false)
            ]
        case .codex:
            return [
                AIToolDataTarget(id: "Library/Application Support/Codex", label: "Codex 应用数据", isShared: false),
                AIToolDataTarget(id: ".codex", label: "Codex 命令行与配置（共用数据）", isShared: true)
            ]
        case .cursor:
            return [
                AIToolDataTarget(id: "Library/Application Support/Cursor", label: "Cursor 应用数据", isShared: false),
                AIToolDataTarget(id: ".cursor", label: "Cursor 项目与对话文本副本（共用数据）", isShared: true)
            ]
        case .ollama:
            return [
                AIToolDataTarget(id: ".ollama", label: "Ollama 模型与配置（共用数据）", isShared: true)
            ]
        }
    }

    func refresh() {
        installations = backend.installedTools()
        selectedDataTargets = [:]
        confirmedToolIDs = []
        outcomes = [:]
        lastMessage = nil
        runningToolIDs = Set(installations.filter { backend.isRunning($0.tool) }.map(\.tool.rawValue))
    }

    func setConfirmed(_ confirmed: Bool, for tool: AIToolUninstallTool) {
        if confirmed { confirmedToolIDs.insert(tool.rawValue) } else { confirmedToolIDs.remove(tool.rawValue) }
    }

    func isConfirmed(_ tool: AIToolUninstallTool) -> Bool {
        confirmedToolIDs.contains(tool.rawValue)
    }

    func toggleDataTarget(_ targetID: String, for tool: AIToolUninstallTool) {
        var targets = selectedDataTargets[tool.rawValue] ?? []
        if targets.contains(targetID) { targets.remove(targetID) } else { targets.insert(targetID) }
        selectedDataTargets[tool.rawValue] = targets
    }

    func isDataTargetSelected(_ targetID: String, for tool: AIToolUninstallTool) -> Bool {
        selectedDataTargets[tool.rawValue]?.contains(targetID) == true
    }

    func selectedTargets(for tool: AIToolUninstallTool) -> [AIToolDataTarget] {
        let selected = selectedDataTargets[tool.rawValue] ?? []
        return Self.dataTargets(for: tool).filter { selected.contains($0.id) }
    }

    func isRunning(_ tool: AIToolUninstallTool) -> Bool {
        runningToolIDs.contains(tool.rawValue)
    }

    @discardableResult
    func execute(tool: AIToolUninstallTool, confirmed: Bool) -> AIToolUninstallOutcome {
        guard confirmed else {
            let outcome = AIToolUninstallOutcome.blocked("尚未确认卸载。")
            outcomes[tool.rawValue] = outcome
            return outcome
        }
        guard let installation = installations.first(where: { $0.tool == tool }) else {
            let outcome = AIToolUninstallOutcome.blocked("应用已不存在，请重新检查。")
            outcomes[tool.rawValue] = outcome
            return outcome
        }
        guard let appURL = safeAppURL(installation.appPath) else {
            let outcome = AIToolUninstallOutcome.blocked("应用包不在允许的应用程序目录内或不是有效应用。")
            outcomes[tool.rawValue] = outcome
            return outcome
        }
        if backend.isRunning(tool) {
            let outcome = AIToolUninstallOutcome.blocked("\(tool.label) 正在运行，请先退出后再卸载。")
            outcomes[tool.rawValue] = outcome
            return outcome
        }
        let selected = selectedTargets(for: tool)
        var dataURLs: [URL] = []
        for target in selected {
            guard let url = safeDataURL(target.id, for: tool) else {
                let outcome = AIToolUninstallOutcome.blocked("所选数据目标不在固定工具数据目录内。")
                outcomes[tool.rawValue] = outcome
                return outcome
            }
            dataURLs.append(url)
        }
        var failedData: [String] = []
        for url in dataURLs {
            do {
                try backend.trashItem(at: url)
            } catch {
                failedData.append(url.lastPathComponent)
            }
        }
        if !failedData.isEmpty {
            let outcome = AIToolUninstallOutcome.failed("数据移除失败，已保留应用程序。")
            outcomes[tool.rawValue] = outcome
            return outcome
        }
        do {
            try backend.trashItem(at: appURL)
        } catch {
            let outcome = AIToolUninstallOutcome.failed(dataURLs.isEmpty ? "应用程序未能移到废纸篓，请检查权限。" : "应用程序未能移到废纸篓，所选数据已移除。")
            outcomes[tool.rawValue] = outcome
            return outcome
        }
        let outcome = AIToolUninstallOutcome.uninstalled(removedData: !dataURLs.isEmpty)
        outcomes[tool.rawValue] = outcome
        installations.removeAll { $0.tool == tool }
        runningToolIDs.remove(tool.rawValue)
        return outcome
    }

    private func safeAppURL(_ path: String) -> URL? {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard url.path.hasSuffix(".app"), !path.contains("/../"), !path.contains("/./") else { return nil }
        if let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]),
           values.isSymbolicLink == true {
            return nil
        }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let type = attributes[.type] as? FileAttributeType,
              type == .typeDirectory else {
            return nil
        }
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        for root in backend.allowedAppRoots {
            let rootStandard = root.standardizedFileURL
            let rootResolved = root.resolvingSymlinksInPath().standardizedFileURL
            if [rootStandard.path, rootResolved.path].contains(where: { parent.path == $0 || parent.path.hasPrefix($0 + "/") }) {
                return url
            }
        }
        return nil
    }

    private func safeDataURL(_ relative: String, for tool: AIToolUninstallTool) -> URL? {
        guard Self.dataTargets(for: tool).contains(where: { $0.id == relative }) else { return nil }
        let components = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty, components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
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
