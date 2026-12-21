import Combine
import Darwin
import Foundation

enum DiskPermissionStatus: Equatable, Sendable {
    case normal
    case needsRepair
    case unknown(String)

    var label: String {
        switch self {
        case .normal: return "主目录权限正常"
        case .needsRepair: return "检测到主目录权限可能需要修复"
        case .unknown(let reason): return "无法检查：\(reason)"
        }
    }
}

enum DiskPermissionRepairOutcome: Equatable, Sendable {
    case completed
    case skipped(String)
    case blocked(String)
    case failed(String)

    var title: String {
        switch self {
        case .completed: return "已完成磁盘读写权限修复"
        case .skipped(let reason): return "跳过：\(reason)"
        case .blocked(let reason): return "已阻止：\(reason)"
        case .failed(let reason): return "失败：\(reason)"
        }
    }
}

@MainActor
protocol DiskPermissionRepairBackend: AnyObject {
    func check() -> DiskPermissionStatus
    func repair() -> DiskPermissionRepairOutcome
}

@MainActor
final class ProcessDiskPermissionRepairBackend: DiskPermissionRepairBackend {
    typealias Runner = (_ executable: String, _ arguments: [String]) -> (status: Int32, stderr: String)?
    typealias Checker = () -> DiskPermissionStatus

    private let checker: Checker
    private let runner: Runner

    init(
        checker: @escaping Checker = ProcessDiskPermissionRepairBackend.defaultCheck,
        runner: @escaping Runner = ProcessDiskPermissionRepairBackend.defaultRunner
    ) {
        self.checker = checker
        self.runner = runner
    }

    func check() -> DiskPermissionStatus {
        checker()
    }

    func repair() -> DiskPermissionRepairOutcome {
        let uid = getuid()
        let command = "/usr/sbin/diskutil resetUserPermissions / \(uid)"
        let script = "do shell script \"\(command)\" with administrator privileges"
        guard let result = runner("/usr/bin/osascript", ["-e", script]) else {
            return .failed("无法启动系统权限修复命令。")
        }
        guard result.status == 0 else {
            return .failed("修复磁盘读写权限失败，可能已取消管理员授权。")
        }
        return .completed
    }

    nonisolated private static func defaultCheck() -> DiskPermissionStatus {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: home.path) else {
            return .unknown("无法读取主目录属性")
        }
        let owner = (attributes[.ownerAccountID] as? NSNumber)?.uint32Value
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.uint16Value ?? 0
        let writable = FileManager.default.isWritableFile(atPath: home.path)
        let readable = FileManager.default.isReadableFile(atPath: home.path)
        if owner == getuid(), (permissions & 0o700) == 0o700, writable, readable {
            return .normal
        }
        return .needsRepair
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

/// F153 · 修复磁盘读写权限真实控制器。
///
/// 先检查当前用户主目录所有者与读写权限；权限正常时跳过，需要修复时经确认调用固定
/// `/usr/sbin/diskutil resetUserPermissions / <uid>`（通过系统管理员授权提示）；不修改其他磁盘或文件。
@MainActor
final class DiskPermissionRepairController: ObservableObject {
    static let shared = DiskPermissionRepairController()

    @Published private(set) var status: DiskPermissionStatus?
    @Published private(set) var lastMessage: String?

    private let backend: DiskPermissionRepairBackend

    init(backend: DiskPermissionRepairBackend = ProcessDiskPermissionRepairBackend()) {
        self.backend = backend
    }

    func refresh() {
        status = backend.check()
        lastMessage = nil
    }

    @discardableResult
    func repair(confirmed: Bool) -> DiskPermissionRepairOutcome {
        guard confirmed else {
            let outcome = DiskPermissionRepairOutcome.blocked("尚未确认修复磁盘读写权限。")
            lastMessage = outcome.title
            return outcome
        }
        let current = backend.check()
        status = current
        switch current {
        case .normal:
            let outcome = DiskPermissionRepairOutcome.skipped("当前用户主目录权限正常，无需修复。")
            lastMessage = outcome.title
            return outcome
        case .unknown(let reason):
            let outcome = DiskPermissionRepairOutcome.failed("无法确认主目录权限状态（\(reason)），未执行修复。")
            lastMessage = outcome.title
            return outcome
        case .needsRepair:
            let outcome = backend.repair()
            switch outcome {
            case .completed:
                status = backend.check()
                lastMessage = outcome.title
            case .skipped, .blocked, .failed:
                lastMessage = outcome.title
            }
            return outcome
        }
    }
}
