import Combine
import Foundation
import ResourceCore

struct BrokenLoginItem: Identifiable, Equatable, Sendable {
    let id: String
    let domain: StartupDomain
    let label: String?
    let fileName: String
    let plistPath: String
    let programPath: String
}

struct SkippedBrokenLoginItem: Equatable, Sendable {
    let fileName: String
    let reason: String
}

struct BrokenLoginItemReport: Equatable, Sendable {
    var candidates: [BrokenLoginItem]
    let skipped: [SkippedBrokenLoginItem]
    let checked: Int
    let malformed: Int
    let unreadable: Int
    let skippedUnverifiable: Int
    let incomplete: [String]
}

enum BrokenLoginItemOutcome: Equatable, Sendable {
    case completed
    case failed(String)
    case restricted(String)

    var title: String {
        switch self {
        case .completed: return "已完成"
        case .failed(let reason): return "失败：\(reason)"
        case .restricted(let reason): return "受限：\(reason)"
        }
    }
}

/// F141 · 失效登录项真实清理控制器。
///
/// - 复用 `LaunchdProgramAudit` 的程序路径失效结论，只允许处理当前用户 `LaunchAgents` 下常规 plist；
/// - 外接卷未挂载或无法读取时跳过，不把暂不可访问当作失效；
/// - 本机 LaunchAgents / Daemons 与其他来源受限，不自动清理；
/// - 移除前 best-effort 尝试 `launchctl bootout` 停止服务，再把 plist 移到废纸篓，可从废纸篓恢复。
@MainActor
final class BrokenLoginItemCleanupController: ObservableObject {
    static let shared = BrokenLoginItemCleanupController()

    @Published private(set) var report: BrokenLoginItemReport?
    @Published private(set) var outcomes: [String: BrokenLoginItemOutcome] = [:]
    @Published private(set) var lastError: String?

    private let auditProvider: () -> LaunchdProgramAudit.Report
    private let userRoot: URL
    private let volumesRoot: URL
    private let moveToTrash: (URL) throws -> Void
    private let stopService: (String) -> Void

    init(
        auditProvider: @escaping () -> LaunchdProgramAudit.Report = { LaunchdProgramAudit.local() },
        userRoot: URL = StartupDomain.userAgent.defaultRoot,
        volumesRoot: URL = URL(fileURLWithPath: "/Volumes", isDirectory: true),
        moveToTrash: @escaping (URL) throws -> Void = {
            try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
        },
        stopService: @escaping (String) -> Void = BrokenLoginItemCleanupController.defaultStopService
    ) {
        self.auditProvider = auditProvider
        self.userRoot = userRoot.standardizedFileURL
        self.volumesRoot = volumesRoot.standardizedFileURL
        self.moveToTrash = moveToTrash
        self.stopService = stopService
    }

    func scan() {
        let audit = auditProvider()
        let rootPrefix = userRoot.path.hasSuffix("/") ? userRoot.path : userRoot.path + "/"
        var candidates: [BrokenLoginItem] = []
        var skipped: [SkippedBrokenLoginItem] = []
        var seen = Set<String>()

        for finding in audit.findings {
            guard finding.domain == .userAgent else {
                skipped.append(SkippedBrokenLoginItem(
                    fileName: finding.fileName,
                    reason: "仅支持当前用户 LaunchAgents，本机或系统服务需要管理员权限。"
                ))
                continue
            }
            let plistURL = URL(fileURLWithPath: finding.id).standardizedFileURL
            guard plistURL.isFileURL,
                  plistURL.path.hasPrefix(rootPrefix),
                  plistURL.pathExtension == "plist" else {
                skipped.append(SkippedBrokenLoginItem(
                    fileName: finding.fileName,
                    reason: "配置文件不在当前用户 LaunchAgents 目录内，已拦截。"
                ))
                continue
            }
            if finding.programPath.hasPrefix("/Volumes/") {
                guard volumeIsMountedAndReadable(for: finding.programPath) else {
                    skipped.append(SkippedBrokenLoginItem(
                        fileName: finding.fileName,
                        reason: "外接卷未挂载或无法读取，已跳过。"
                    ))
                    continue
                }
            }
            guard seen.insert(plistURL.path).inserted else { continue }
            candidates.append(BrokenLoginItem(
                id: plistURL.path,
                domain: finding.domain,
                label: finding.label,
                fileName: finding.fileName,
                plistPath: plistURL.path,
                programPath: finding.programPath
            ))
        }

        report = BrokenLoginItemReport(
            candidates: candidates.sorted { $0.id < $1.id },
            skipped: skipped,
            checked: audit.checked,
            malformed: audit.malformed,
            unreadable: audit.unreadable,
            skippedUnverifiable: audit.skippedUnverifiable,
            incomplete: audit.incomplete
        )
        outcomes = [:]
        lastError = nil
    }

    @discardableResult
    func remove(_ item: BrokenLoginItem) -> BrokenLoginItemOutcome {
        guard let current = report?.candidates.contains(where: { $0.id == item.id }), current else {
            let outcome = BrokenLoginItemOutcome.restricted("该项不在当前检查结果中，请重新检查。")
            outcomes[item.id] = outcome
            return outcome
        }
        let rootPrefix = userRoot.path.hasSuffix("/") ? userRoot.path : userRoot.path + "/"
        let url = URL(fileURLWithPath: item.plistPath).standardizedFileURL
        guard url.path.hasPrefix(rootPrefix), url.pathExtension == "plist" else {
            let outcome = BrokenLoginItemOutcome.restricted("配置文件不在当前用户 LaunchAgents 目录内，已拦截。")
            outcomes[item.id] = outcome
            return outcome
        }
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true,
              values.isSymbolicLink != true else {
            let outcome = BrokenLoginItemOutcome.failed("配置文件不存在或不是常规文件，已拒绝移除。")
            outcomes[item.id] = outcome
            lastError = outcome.title
            return outcome
        }
        if let label = item.label, !label.isEmpty, !label.contains("/") {
            stopService(label)
        }
        do {
            try moveToTrash(url)
            if var updated = report {
                updated.candidates.removeAll { $0.id == item.id }
                report = updated
            }
            outcomes[item.id] = .completed
            lastError = nil
            return .completed
        } catch {
            let outcome = BrokenLoginItemOutcome.failed("无法移到废纸篓，请检查文件权限。")
            outcomes[item.id] = outcome
            lastError = outcome.title
            return outcome
        }
    }

    private func volumeIsMountedAndReadable(for programPath: String) -> Bool {
        let components = programPath.split(separator: "/")
        guard components.count >= 2, components[0] == "Volumes" else { return false }
        let volume = volumesRoot.appendingPathComponent(String(components[1])).path
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: volume, isDirectory: &isDirectory)
            && isDirectory.boolValue
            && FileManager.default.isReadableFile(atPath: volume)
    }

    nonisolated private static func defaultStopService(_ label: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["bootout", "gui/\(getuid())/\(label)"]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try? process.run()
        process.waitUntilExit()
    }
}
