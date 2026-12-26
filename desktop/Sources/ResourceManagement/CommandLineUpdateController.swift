import AppKit
import Combine
import Foundation
import os
import ResourceCore

struct CommandLineUpdateItem: Identifiable, Equatable, Sendable {
    let name: String
    let installedVersions: [String]
    let currentVersion: String
    var managed: ManagedCLITool? = nil

    var id: String { name }

    var installedDescription: String {
        installedVersions.isEmpty ? "未知" : installedVersions.joined(separator: ", ")
    }
}

enum CommandLineUpdateError: Error, Equatable, Sendable {
    case brewUnavailable
    case commandFailed
    case migrationNeeded
    case invalidJSON

    var message: String {
        switch self {
        case .brewUnavailable: return "未找到 Homebrew，未检测命令行更新。"
        case .commandFailed: return "读取 Homebrew 可更新项失败，请稍后重试。"
        case .migrationNeeded: return "有已安装的 formula 已改名。请在终端运行 brew outdated 查看 Homebrew 的迁移提示，处理后再检查。"
        case .invalidJSON: return "Homebrew 返回内容无法识别。"
        }
    }
}

enum CommandLineUpdateOutcome: Equatable, Sendable {
    case completed
    case blocked(String)
    case failed(String)
    case skipped(String)

    var title: String {
        switch self {
        case .completed: return "已完成"
        case .blocked(let reason): return "需先退出：\(reason)"
        case .failed(let reason): return "失败：\(reason)"
        case .skipped(let reason): return "跳过：\(reason)"
        }
    }
}

struct BrewCommandResult: Sendable {
    let status: Int32
    let stdout: Data
    let stderr: String
}

@MainActor
protocol CommandLineUpdateBackend: AnyObject {
    func detectOutdated() async -> Result<[CommandLineUpdateItem], CommandLineUpdateError>
    func isRunning(_ item: CommandLineUpdateItem) -> Bool
    func upgrade(_ item: CommandLineUpdateItem) async -> CommandLineUpdateOutcome
}

/// F032 / F033 · Homebrew formula 真实更新检测与队列升级控制器。
///
/// - 使用固定 Homebrew 可执行文件调用 `brew outdated --json=v2 --formula` 检测可更新 formula；
/// - 按队列执行 `brew upgrade <name>`，正在使用的工具先阻止升级并提示退出；
/// - 失败项保留以便单独或批量重试，完成后从列表移除；不自动安装 Homebrew、不修改其他渠道。
/// - Codex 与 Android 平台工具先核对本机管理器；显式升级后回读安装版本。
@MainActor
final class CommandLineUpdateController: ObservableObject {
    static let shared = CommandLineUpdateController()

    @Published private(set) var items: [CommandLineUpdateItem] = []
    @Published private(set) var outcomes: [String: CommandLineUpdateOutcome] = [:]
    @Published private(set) var selected: Set<String> = []
    @Published private(set) var isLoading = false
    @Published private(set) var detection: Detection = .idle
    enum Detection { case idle, checked, failed }
    @Published private(set) var isRunningQueue = false
    @Published private(set) var lastMessage: String?
    @Published private(set) var knownToolsBusy = false
    @Published private(set) var toolsNotice: String?

    private let backend: CommandLineUpdateBackend

    init(backend: CommandLineUpdateBackend = HomebrewCommandLineUpdateBackend()) {
        self.backend = backend
    }

    func refresh() async {
        guard !isLoading, !isRunningQueue, !knownToolsBusy else { return }
        isLoading = true
        defer { isLoading = false }
        let result = await backend.detectOutdated()
        switch result {
        case .success(let list):
            detection = .checked
            items = list + items.filter { $0.managed != nil && !list.map(\.id).contains($0.id) }
            let ids = Set(items.map(\.name))
            selected.formIntersection(ids)
            outcomes = outcomes.filter { ids.contains($0.key) }
            lastMessage = list.isEmpty ? "没有检测到可更新的 Homebrew formula。" : nil
        case .failure(let error):
            detection = .failed
            lastMessage = error.message
        }
    }

    func toggleSelection(_ item: CommandLineUpdateItem) {
        if selected.contains(item.name) {
            selected.remove(item.name)
        } else {
            selected.insert(item.name)
        }
    }

    func checkKnownTools() async {
        guard !knownToolsBusy, !isLoading, !isRunningQueue else { return }
        knownToolsBusy = true
        defer { knownToolsBusy = false }
        let installations = ManagedCLITool.installed()
        var updates: [CommandLineUpdateItem] = [], failed: [String] = []
        for tool in installations {
            do {
                let latest = try await tool.latest()
                if tool.arguments(version: latest) != nil {
                    updates.append(.init(name: tool.name, installedVersions: [tool.local], currentVersion: latest, managed: tool))
                }
            } catch { failed.append(tool.name) }
            if Task.isCancelled { return }
        }
        let managedIDs = Set(updates.map(\.id))
        items = items.filter { $0.managed == nil && !managedIDs.contains($0.id) } + updates
        selected.formIntersection(Set(items.map(\.id)))
        toolsNotice = failed.isEmpty ? nil : "无法检查：" + failed.joined(separator: "、")
    }

    func selectAll() {
        selected = Set(items.map(\.name))
    }

    func clearSelection() {
        selected.removeAll()
    }

    @discardableResult
    func upgrade(_ item: CommandLineUpdateItem) async -> CommandLineUpdateOutcome {
        guard !isRunningQueue, !isLoading, !knownToolsBusy else { return .skipped("有任务正在运行。") }
        isRunningQueue = true
        defer { isRunningQueue = false }
        return await performUpgrade(item)
    }

    private func performUpgrade(_ item: CommandLineUpdateItem) async -> CommandLineUpdateOutcome {
        if backend.isRunning(item) {
            let outcome = CommandLineUpdateOutcome.blocked("请先退出 \(item.name) 再升级。")
            outcomes[item.name] = outcome
            return outcome
        }
        let outcome = await backend.upgrade(item)
        outcomes[item.name] = outcome
        if outcome == .completed {
            items.removeAll { $0.name == item.name }
            selected.remove(item.name)
            outcomes.removeValue(forKey: item.name)
        }
        return outcome
    }

    func upgradeSelected() async {
        guard !isRunningQueue, !isLoading, !knownToolsBusy else { return }
        isRunningQueue = true
        defer { isRunningQueue = false }
        let targets = items.filter { selected.contains($0.name) }
        guard !targets.isEmpty else {
            lastMessage = "请先选择要升级的 Homebrew formula。"
            return
        }
        lastMessage = nil
        var hadFailure = false
        for item in targets {
            let outcome = await performUpgrade(item)
            if case .failed = outcome { hadFailure = true }
            if case .blocked = outcome { hadFailure = true }
        }
        if hadFailure { lastMessage = "部分更新未完成，可重试失败项。" }
    }

    func retryFailed() async {
        guard !isRunningQueue, !isLoading, !knownToolsBusy else { return }
        isRunningQueue = true
        defer { isRunningQueue = false }
        let targets = items.filter { item in
            guard let outcome = outcomes[item.name] else { return false }
            switch outcome {
            case .failed, .blocked: return true
            case .completed, .skipped: return false
            }
        }
        guard !targets.isEmpty else {
            lastMessage = "没有需要重试的失败项。"
            return
        }
        lastMessage = nil
        var hadFailure = false
        for item in targets {
            let outcome = await performUpgrade(item)
            if case .failed = outcome { hadFailure = true }
            if case .blocked = outcome { hadFailure = true }
        }
        if hadFailure { lastMessage = "仍有更新未完成，可退出相关工具后再次重试。" }
    }

    func outcome(for item: CommandLineUpdateItem) -> CommandLineUpdateOutcome? {
        outcomes[item.name]
    }

    func reset() {
        detection = .idle
        items = []
        outcomes = [:]
        selected = []
        lastMessage = nil
    }
}

@MainActor
final class HomebrewCommandLineUpdateBackend: CommandLineUpdateBackend {
    typealias Runner = (_ executable: String, _ arguments: [String]) async -> BrewCommandResult?

    private let runner: Runner
    private let brewCandidates: [String]

    init(
        brewCandidates: [String] = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"],
        runner: @escaping Runner = HomebrewCommandLineUpdateBackend.defaultRunner
    ) {
        self.brewCandidates = brewCandidates
        self.runner = runner
    }

    func detectOutdated() async -> Result<[CommandLineUpdateItem], CommandLineUpdateError> {
        guard let brew = brewPath() else { return .failure(.brewUnavailable) }
        guard let result = await runner(brew, ["outdated", "--json=v2", "--formula"]) else {
            return .failure(.commandFailed)
        }
        guard result.status == 0 else {
            let detail = result.stderr.lowercased()
            return .failure(detail.contains("was renamed to") || detail.contains("brew migrate ") ? .migrationNeeded : .commandFailed)
        }
        return Self.parseOutdated(result.stdout)
    }

    func isRunning(_ item: CommandLineUpdateItem) -> Bool {
        if let tool = item.managed {
            let names = tool.kind == .android ? ["adb", "fastboot"] : ["codex"]
            if names.contains(where: processMayBeRunning) { return true }
        }
        return NSWorkspace.shared.runningApplications.contains { app in
            app.executableURL?.lastPathComponent == item.name
                || app.localizedName == item.name
        }
    }

    private func processMayBeRunning(_ name: String) -> Bool {
        // Fixed process names only. pgrep exit 1 is the sole "no match" result.
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        proc.arguments = ["-x", name]
        proc.standardOutput = FileHandle.nullDevice; proc.standardError = FileHandle.nullDevice
        do { try proc.run(); proc.waitUntilExit(); return proc.terminationStatus != 1 } catch { return true }
    }

    func upgrade(_ item: CommandLineUpdateItem) async -> CommandLineUpdateOutcome {
        if let tool = item.managed {
            guard ManagedCLITool.installed().contains(tool), let arguments = tool.arguments(version: item.currentVersion) else {
                return .skipped("安装来源或版本已变化，请重新检查。")
            }
            guard let result = await runner(tool.executable, arguments), result.status == 0 else {
                return .failed("请在对应包管理器中检查权限或重试。")
            }
            guard let now = ManagedCLITool.installed().first(where: { $0.kind == tool.kind && $0.prefix == tool.prefix }),
                  let order = ResourceCore.DotVersion.compare(now.local, item.currentVersion), order != .orderedAscending else {
                return .failed("命令已退出，但未核实已安装的新版本。")
            }
            return .completed
        }
        guard !item.name.isEmpty, !item.name.hasPrefix("-"), !item.name.contains("\n") else {
            return .failed("formula 名称不合法，未执行升级。")
        }
        guard let brew = brewPath() else {
            return .failed("未找到 Homebrew，未执行升级。")
        }
        guard let result = await runner(brew, ["upgrade", item.name]) else {
            return .failed("无法启动 Homebrew，未执行升级。")
        }
        guard result.status == 0 else {
            return .failed("升级 \(item.name) 失败，请稍后重试。")
        }
        return .completed
    }

    private func brewPath() -> String? {
        brewCandidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func parseOutdated(_ data: Data) -> Result<[CommandLineUpdateItem], CommandLineUpdateError> {
        struct Payload: Decodable {
            struct Formula: Decodable {
                let name: String
                let installed_versions: [String]?
                let current_version: String?
            }
            let formulae: [Formula]
        }
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data) else {
            return .failure(.invalidJSON)
        }
        let items = payload.formulae.map { formula in
            CommandLineUpdateItem(
                name: formula.name,
                installedVersions: formula.installed_versions ?? [],
                currentVersion: formula.current_version ?? ""
            )
        }.sorted { $0.name < $1.name }
        return .success(items)
    }

    nonisolated private static func defaultRunner(executable: String, arguments: [String]) async -> BrewCommandResult? {
        await Task.detached(priority: .userInitiated) {
            runSync(executable: executable, arguments: arguments)
        }.value
    }

    nonisolated private static func runSync(executable: String, arguments: [String]) -> BrewCommandResult? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        // Drain both streams independently; a verbose upgrade can fill a pipe before exiting.
        let outPipe = Pipe(), errPipe = Pipe()
        process.standardOutput = outPipe; process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = URL(fileURLWithPath: executable).deletingLastPathComponent().path + ":/usr/bin:/bin:/usr/sbin:/sbin"
        process.environment = env
        do {
            try process.run()
        } catch {
            return nil
        }
        let errData = OSAllocatedUnfairLock(initialState: Data())
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            let data = errPipe.fileHandleForReading.readDataToEndOfFile()
            errData.withLock { $0 = data }
            group.leave()
        }
        let out = outPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit(); group.wait()
        let err = errData.withLock { String(decoding: $0, as: UTF8.self) }
        return BrewCommandResult(status: process.terminationStatus, stdout: out, stderr: err)
    }
}
