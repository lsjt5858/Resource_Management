import Combine
import Foundation

enum PeriodicMaintenanceScope: String, CaseIterable, Equatable, Sendable {
    case daily
    case weekly
    case monthly

    var label: String {
        switch self {
        case .daily: return "每日"
        case .weekly: return "每周"
        case .monthly: return "每月"
        }
    }
}

enum PeriodicMaintenanceOutcome: Equatable, Sendable {
    case completed(String)
    case skipped(String)
    case blocked(String)
    case failed(String)

    var title: String {
        switch self {
        case .completed(let detail): return detail.isEmpty ? "已完成" : "已完成：\(detail)"
        case .skipped(let reason): return "跳过：\(reason)"
        case .blocked(let reason): return "已阻止：\(reason)"
        case .failed(let reason): return "失败：\(reason)"
        }
    }
}

@MainActor
protocol PeriodicMaintenanceBackend: AnyObject {
    var isAvailable: Bool { get }
    func run(scopes: [PeriodicMaintenanceScope]) -> PeriodicMaintenanceOutcome
}

@MainActor
final class ProcessPeriodicMaintenanceBackend: PeriodicMaintenanceBackend {
    typealias Runner = (_ executable: String, _ arguments: [String]) -> (status: Int32, stderr: String)?

    private let available: Bool
    private let runner: Runner

    init(
        available: Bool = ProcessPeriodicMaintenanceBackend.defaultAvailable,
        runner: @escaping Runner = ProcessPeriodicMaintenanceBackend.defaultRunner
    ) {
        self.available = available
        self.runner = runner
    }

    var isAvailable: Bool { available }

    func run(scopes: [PeriodicMaintenanceScope]) -> PeriodicMaintenanceOutcome {
        guard available else {
            return .skipped("当前 macOS 未提供 /usr/sbin/periodic，未执行系统例行维护。")
        }
        guard !scopes.isEmpty else {
            return .skipped("未选择每日、每周或每月维护范围。")
        }
        let arguments = scopes.map(\.rawValue).joined(separator: " ")
        let command = "/usr/sbin/periodic \(arguments)"
        let script = "do shell script \"\(command)\" with administrator privileges"
        guard let result = runner("/usr/bin/osascript", ["-e", script]) else {
            return .failed("无法启动系统例行维护命令。")
        }
        guard result.status == 0 else {
            return .failed("系统例行维护失败，可能已取消管理员授权。")
        }
        return .completed("已执行 \(scopes.map(\.label).joined(separator: "、")) 系统例行维护")
    }

    nonisolated private static var defaultAvailable: Bool {
        FileManager.default.isExecutableFile(atPath: "/usr/sbin/periodic")
    }

    nonisolated private static func defaultRunner(_ executable: String, _ arguments: [String]) -> (status: Int32, stderr: String)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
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
}

/// F155 · 执行系统例行维护真实控制器。
///
/// 使用固定 `/usr/sbin/periodic` 执行 daily/weekly/monthly（经管理员授权）；
/// 当前 macOS 已移除 periodic 时明确跳过，不伪造成功；需确认后执行，不修改其他设置。
@MainActor
final class PeriodicMaintenanceController: ObservableObject {
    static let shared = PeriodicMaintenanceController()

    @Published private(set) var isAvailable = false
    @Published private(set) var lastMessage: String?

    private let backend: PeriodicMaintenanceBackend

    init(backend: PeriodicMaintenanceBackend = ProcessPeriodicMaintenanceBackend()) {
        self.backend = backend
    }

    func refresh() {
        isAvailable = backend.isAvailable
        lastMessage = nil
    }

    @discardableResult
    func run(scopes: [PeriodicMaintenanceScope], confirmed: Bool) -> PeriodicMaintenanceOutcome {
        guard confirmed else {
            let outcome = PeriodicMaintenanceOutcome.blocked("尚未确认执行系统例行维护。")
            lastMessage = outcome.title
            return outcome
        }
        guard !scopes.isEmpty else {
            let outcome = PeriodicMaintenanceOutcome.skipped("未选择每日、每周或每月维护范围。")
            lastMessage = outcome.title
            return outcome
        }
        if !backend.isAvailable {
            let outcome = PeriodicMaintenanceOutcome.skipped("当前 macOS 未提供 /usr/sbin/periodic，未执行系统例行维护。")
            lastMessage = outcome.title
            return outcome
        }
        let outcome = backend.run(scopes: scopes)
        lastMessage = outcome.title
        return outcome
    }
}
