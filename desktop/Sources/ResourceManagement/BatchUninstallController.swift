import AppKit
import Combine
import Foundation
import ResourceCore

enum BatchUninstallOutcome: Equatable, Sendable {
    case removedAppAndData
    case clearedData
    case blocked(String)
    case failed(String)

    var title: String {
        switch self {
        case .removedAppAndData: return "已卸载应用并清理所选数据"
        case .clearedData: return "已清理所选数据（保留应用包）"
        case .blocked(let reason): return "已阻止：\(reason)"
        case .failed(let reason): return "失败：\(reason)"
        }
    }
}

struct BatchUninstallItemResult: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let outcome: BatchUninstallOutcome
    let detail: String?

    var title: String {
        detail.map { "\(name)：\(outcome.title)（\($0)）" } ?? "\(name)：\(outcome.title)"
    }
}

@MainActor
protocol BatchUninstallBackend: AnyObject {
    var homeDirectory: URL { get }
    var allowedAppRoots: [URL] { get }
    func isAppRunning(bundleID: String?) -> Bool
    func trashItem(at url: URL) throws
}

@MainActor
final class ProcessBatchUninstallBackend: BatchUninstallBackend {
    typealias TrashHandler = (URL) throws -> Void

    let homeDirectory: URL
    let allowedAppRoots: [URL]
    private let runningCheck: (String?) -> Bool
    private let trashHandler: TrashHandler

    init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        allowedAppRoots: [URL]? = nil,
        isRunning: @escaping (String?) -> Bool = { bundleID in
            guard let bundleID, !bundleID.isEmpty else { return false }
            return !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
        },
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

    func isAppRunning(bundleID: String?) -> Bool {
        runningCheck(bundleID)
    }

    func trashItem(at url: URL) throws {
        try trashHandler(url)
    }
}

@MainActor
final class PreviewBatchUninstallBackend: BatchUninstallBackend {
    let homeDirectory = URL(fileURLWithPath: "/Users/example", isDirectory: true)
    let allowedAppRoots = [URL(fileURLWithPath: "/Applications", isDirectory: true)]

    func isAppRunning(bundleID: String?) -> Bool { false }

    func trashItem(at url: URL) throws {
        throw CocoaError(.fileWriteNoPermission)
    }
}

/// F020 · 批量卸载与仅清理数据真实控制器。
///
/// - 仅对已选应用生成计划，逐项选择「卸载并清理所选数据」或「仅清理数据（保留程序）」；
/// - 数据候选来自只读残留检查，且执行前再次校验家目录固定类别路径；
/// - 逐项确认后才能执行；只把应用包和/或所选数据移到废纸篓；
/// - 系统应用路径、正在运行的应用、符号链接逃逸与共享数据目标一律阻止。
@MainActor
final class BatchUninstallController: ObservableObject {
    typealias RemnantScanner = @Sendable (String, String?) -> AppRemnantAudit.Report

    @Published private(set) var apps: [InstalledApp]
    @Published private(set) var selectedAppIDs: Set<String> = []
    @Published private(set) var modes: [String: UninstallBatchPlanner.Mode] = [:]
    @Published private(set) var findingsByApp: [String: [AppRemnantAudit.Finding]] = [:]
    @Published private(set) var selectedTargets: [String: Set<String>] = [:]
    @Published private(set) var confirmedAppIDs: Set<String> = []
    @Published private(set) var results: [String: BatchUninstallItemResult] = [:]
    @Published private(set) var lastMessage: String?

    private let backend: BatchUninstallBackend
    private let scanner: RemnantScanner

    init(
        apps: [InstalledApp],
        backend: BatchUninstallBackend = ProcessBatchUninstallBackend(),
        scanner: @escaping RemnantScanner = { name, bundleID in
            AppRemnantAudit.local(name: name, bundleID: bundleID)
        }
    ) {
        self.apps = apps
        self.backend = backend
        self.scanner = scanner
    }

    func updateApps(_ apps: [InstalledApp]) {
        self.apps = apps
        let ids = Set(apps.map(\.id))
        selectedAppIDs.formIntersection(ids)
        modes = modes.filter { ids.contains($0.key) }
        findingsByApp = findingsByApp.filter { ids.contains($0.key) }
        selectedTargets = selectedTargets.filter { ids.contains($0.key) }
        confirmedAppIDs.formIntersection(ids)
        results = results.filter { ids.contains($0.key) }
    }

    func setSelected(_ selected: Bool, for appID: String) {
        if selected { selectedAppIDs.insert(appID) } else { selectedAppIDs.remove(appID) }
    }

    func setMode(_ mode: UninstallBatchPlanner.Mode, for appID: String) {
        modes[appID] = mode
    }

    func mode(for appID: String) -> UninstallBatchPlanner.Mode {
        modes[appID] ?? .removeAppAndSelectedData
    }

    func setConfirmed(_ confirmed: Bool, for appID: String) {
        if confirmed { confirmedAppIDs.insert(appID) } else { confirmedAppIDs.remove(appID) }
    }

    func isConfirmed(_ appID: String) -> Bool {
        confirmedAppIDs.contains(appID)
    }

    func toggleTarget(_ path: String, for appID: String) {
        var targets = selectedTargets[appID] ?? []
        if targets.contains(path) { targets.remove(path) } else { targets.insert(path) }
        selectedTargets[appID] = targets
    }

    func isTargetSelected(_ path: String, for appID: String) -> Bool {
        selectedTargets[appID]?.contains(path) == true
    }

    func loadCandidates(_ report: AppRemnantAudit.Report, for appID: String) {
        findingsByApp[appID] = report.findings
        let paths = Set(report.findings.map(\.path))
        selectedTargets[appID] = (selectedTargets[appID] ?? []).intersection(paths)
        results.removeValue(forKey: appID)
    }

    func scanRemnants(for appID: String) async -> AppRemnantAudit.Report? {
        guard let app = apps.first(where: { $0.id == appID }) else { return nil }
        let name = app.name
        let bundleID = UninstallAuditSubject(app).bundleID
        let scanner = self.scanner
        let report = await Task.detached(priority: .utility) {
            scanner(name, bundleID)
        }.value
        loadCandidates(report, for: appID)
        return report
    }

    func configureForPreview() {
        selectedAppIDs = Set(apps.map(\.id))
        for app in apps {
            modes[app.id] = .removeAppAndSelectedData
            let key = UninstallAuditSubject(app).bundleID ?? app.name
            let findings = [
                AppRemnantAudit.Finding(
                    id: "Library/Caches/\(key)",
                    category: "缓存",
                    path: "Library/Caches/\(key)",
                    confidence: .bundleIDExact,
                    isDirectory: true
                ),
                AppRemnantAudit.Finding(
                    id: "Library/Application Support/\(app.name)",
                    category: "应用支持",
                    path: "Library/Application Support/\(app.name)",
                    confidence: .nameOnly,
                    isDirectory: true
                )
            ]
            findingsByApp[app.id] = findings
            selectedTargets[app.id] = Set(findings.map(\.path))
            confirmedAppIDs.insert(app.id)
        }
    }

    func plan() -> UninstallBatchPlanner.Plan {
        let selectedApps = apps.filter { selectedAppIDs.contains($0.id) }
        let requests = selectedApps.map { app -> UninstallBatchPlanner.Request in
            let findings = findingsByApp[app.id] ?? []
            let selected = selectedTargets[app.id] ?? []
            let dataTargets = findings.map(\.path).filter { selected.contains($0) }
            return UninstallBatchPlanner.Request(
                name: app.name,
                appPath: app.path,
                bundleID: UninstallAuditSubject(app).bundleID,
                mode: mode(for: app.id),
                dataTargets: dataTargets,
                isConfirmed: isConfirmed(app.id)
            )
        }
        return UninstallBatchPlanner.makePlan(requests)
    }

    /// 通过共享操作队列执行批量卸载：与清理、优化、更新等独占操作互斥排队。
    func executeQueued() async -> [String: BatchUninstallItemResult] {
        var output: [String: BatchUninstallItemResult] = [:]
        _ = await OperationQueueCenterController.shared.enqueue(
            kind: .uninstall,
            title: "批量卸载与仅清理数据"
        ) { @MainActor in
            output = self.execute()
            if output.isEmpty {
                return .skipped(self.lastMessage ?? "批量计划尚未就绪。")
            }
            return .completed("已处理 \(output.count) 个应用")
        }
        return output
    }

    @discardableResult
    func execute() -> [String: BatchUninstallItemResult] {
        let selectedApps = apps.filter { selectedAppIDs.contains($0.id) }
        let plan = plan()
        guard plan.canProceed else {
            let issue = plan.batchIssues.first?.message
                ?? plan.items.compactMap { $0.issues.first?.message }.first
                ?? "批量计划尚未就绪，请逐项确认并选择数据目标。"
            lastMessage = issue
            return [:]
        }
        lastMessage = nil
        var newResults: [String: BatchUninstallItemResult] = [:]
        for (app, item) in zip(selectedApps, plan.items) {
            let result = execute(app: app, item: item)
            newResults[app.id] = result
            results[app.id] = result
        }
        return newResults
    }

    private func execute(app: InstalledApp, item: UninstallBatchPlanner.Item) -> BatchUninstallItemResult {
        guard item.isReady else {
            return BatchUninstallItemResult(
                id: app.id,
                name: app.name,
                outcome: .blocked(item.issues.map(\.message).joined(separator: " ")),
                detail: nil
            )
        }
        let appURL = URL(fileURLWithPath: item.appPath).standardizedFileURL
        if !isAllowedAppPath(appURL) {
            return BatchUninstallItemResult(
                id: app.id,
                name: app.name,
                outcome: .blocked("应用包不在允许的应用程序目录内。"),
                detail: nil
            )
        }
        if backend.isAppRunning(bundleID: item.bundleID) {
            return BatchUninstallItemResult(
                id: app.id,
                name: app.name,
                outcome: .blocked("应用正在运行，请先退出后再操作。"),
                detail: nil
            )
        }
        var dataURLs: [URL] = []
        for relative in item.dataTargets {
            guard let url = safeDataURL(relative) else {
                return BatchUninstallItemResult(
                    id: app.id,
                    name: app.name,
                    outcome: .blocked("所选数据目标不在允许的用户数据目录内。"),
                    detail: nil
                )
            }
            dataURLs.append(url)
        }

        let failedData = trash(dataURLs)
        if item.mode == .clearDataOnly {
            if failedData.isEmpty {
                return BatchUninstallItemResult(id: app.id, name: app.name, outcome: .clearedData, detail: nil)
            }
            return BatchUninstallItemResult(
                id: app.id,
                name: app.name,
                outcome: .failed("部分数据清理失败（\(failedData.count) 项），应用包未移除。"),
                detail: failedData.joined(separator: "、")
            )
        }

        guard FileManager.default.fileExists(atPath: appURL.path) else {
            return BatchUninstallItemResult(
                id: app.id,
                name: app.name,
                outcome: .blocked("应用包不存在，可能已被移除。"),
                detail: nil
            )
        }
        if !failedData.isEmpty {
            return BatchUninstallItemResult(
                id: app.id,
                name: app.name,
                outcome: .failed("数据清理失败，已保留应用包。"),
                detail: failedData.joined(separator: "、")
            )
        }
        do {
            try backend.trashItem(at: appURL)
            return BatchUninstallItemResult(id: app.id, name: app.name, outcome: .removedAppAndData, detail: nil)
        } catch {
            return BatchUninstallItemResult(
                id: app.id,
                name: app.name,
                outcome: .failed(dataURLs.isEmpty ? "应用包未能移到废纸篓，请检查权限。" : "应用包未能移到废纸篓，所选数据已清理。"),
                detail: nil
            )
        }
    }

    private func trash(_ urls: [URL]) -> [String] {
        var failed: [String] = []
        for url in urls {
            do {
                try backend.trashItem(at: url)
            } catch {
                failed.append(url.lastPathComponent)
            }
        }
        return failed
    }

    private func isAllowedAppPath(_ url: URL) -> Bool {
        let path = url.path
        guard path.hasSuffix(".app"), !path.contains("/../"), !path.contains("/./") else { return false }
        if let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]),
           values.isSymbolicLink == true {
            return false
        }
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        for root in backend.allowedAppRoots {
            let rootStandard = root.standardizedFileURL
            let rootResolved = root.resolvingSymlinksInPath().standardizedFileURL
            let roots = [rootStandard.path, rootResolved.path]
            if roots.contains(where: { parent.path == $0 || parent.path.hasPrefix($0 + "/") }) {
                return true
            }
        }
        return false
    }

    private static let allowedDataPrefixes = [
        "Library/Application Support/",
        "Library/Caches/",
        "Library/Preferences/",
        "Library/Logs/",
        "Library/Saved Application State/",
        "Library/Containers/",
        "Library/HTTPStorages/",
        "Library/WebKit/"
    ]

    private func safeDataURL(_ relative: String) -> URL? {
        if relative.hasPrefix(AppRemnantAudit.tempCachePrefix) || relative.hasPrefix(AppRemnantAudit.tempDirectoryPrefix) {
            let isCache = relative.hasPrefix(AppRemnantAudit.tempCachePrefix)
            let prefix = isCache ? AppRemnantAudit.tempCachePrefix : AppRemnantAudit.tempDirectoryPrefix
            let name = String(relative.dropFirst(prefix.count))
            guard !name.isEmpty, !name.contains("/"), name != ".", name != "..", !name.contains(".."),
                  !name.utf8.contains(0) else { return nil }
            let root = isCache
                ? AppRemnantAudit.darwinUserCacheDirectory()
                : URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            guard let root else { return nil }
            let standardizedRoot = root.standardizedFileURL
            if let values = try? standardizedRoot.resourceValues(forKeys: [.isSymbolicLinkKey]),
               values.isSymbolicLink == true { return nil }
            let url = standardizedRoot.appendingPathComponent(name).standardizedFileURL
            guard url.deletingLastPathComponent().path == standardizedRoot.path else { return nil }
            if let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]),
               values.isSymbolicLink == true { return nil }
            return url
        }
        guard let prefix = Self.allowedDataPrefixes.first(where: { relative.hasPrefix($0) }),
              relative.count > prefix.count else { return nil }
        let home = backend.homeDirectory.standardizedFileURL
        let homePath = home.path.hasSuffix("/") ? String(home.path.dropLast()) : home.path
        let url = home.appendingPathComponent(relative).standardizedFileURL
        guard url.path.hasPrefix(homePath + "/") else { return nil }
        let categoryRoot = home.appendingPathComponent(String(prefix.dropLast()), isDirectory: true)
        if let values = try? categoryRoot.resourceValues(forKeys: [.isSymbolicLinkKey]),
           values.isSymbolicLink == true {
            return nil
        }
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let categoryResolved = categoryRoot.resolvingSymlinksInPath().standardizedFileURL
        let homeResolved = home.resolvingSymlinksInPath().standardizedFileURL
        guard categoryResolved.path == homeResolved.path
                || categoryResolved.path.hasPrefix(homeResolved.path + "/") else {
            return nil
        }
        guard parent.path == categoryResolved.path || parent.path.hasPrefix(categoryResolved.path + "/") else {
            return nil
        }
        return url
    }
}
