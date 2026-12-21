import Combine
import Foundation
import ResourceCore

enum HardwareHelperInstallOutcome: Equatable, Sendable {
    case completed(String)
    case blocked(String)
    case failed(String)

    var title: String {
        switch self {
        case .completed(let detail): return detail.isEmpty ? "已完成" : detail
        case .blocked(let reason): return "已阻止：\(reason)"
        case .failed(let reason): return "失败：\(reason)"
        }
    }
}

@MainActor
protocol HardwareHelperInstallerBackend: AnyObject {
    var sourcePath: String { get }
    var targetPath: String { get }
    func isInstalled() -> Bool
    func restoreSystemDefaults() -> Bool
    func install() -> HardwareHelperInstallOutcome
    func remove() -> HardwareHelperInstallOutcome
}

@MainActor
final class ProcessHardwareHelperInstallerBackend: HardwareHelperInstallerBackend {
    typealias Runner = (_ executable: String, _ arguments: [String]) -> (status: Int32, stderr: String)?

    let sourcePath: String
    let targetPath: String
    private let runner: Runner
    private let restoreHandler: (() -> Bool)?
    private let fileManager = FileManager.default

    init(
        sourcePath: String = ProcessHardwareHelperInstallerBackend.defaultSourcePath,
        targetPath: String = "/usr/local/libexec/mole-hardware-helper",
        runner: @escaping Runner = ProcessHardwareHelperInstallerBackend.defaultRunner,
        restoreHandler: (() -> Bool)? = nil
    ) {
        self.sourcePath = sourcePath
        self.targetPath = targetPath
        self.runner = runner
        self.restoreHandler = restoreHandler
    }

    func isInstalled() -> Bool {
        fileManager.isExecutableFile(atPath: targetPath)
    }

    func restoreSystemDefaults() -> Bool {
        if let restoreHandler { return restoreHandler() }
        guard isInstalled() else { return true }
        let helper = ProcessHardwareHelperBackend(helperPath: URL(fileURLWithPath: targetPath))
        let fanRestored = helper.setFanMode(.systemAuto) == nil
        let batteryRestored = helper.setBatteryMode(.systemDefault, limitPercent: 80) == nil
        return fanRestored && batteryRestored
    }

    func install() -> HardwareHelperInstallOutcome {
        guard fileManager.isExecutableFile(atPath: sourcePath) else {
            return .failed("未找到可执行的硬件助手安装源。")
        }
        let command = "/usr/bin/install -d -m 755 /usr/local/libexec && /usr/bin/install -m 755 '\(escape(sourcePath))' '\(escape(targetPath))'"
        let script = "do shell script \"\(command)\" with administrator privileges"
        guard let result = runner("/usr/bin/osascript", ["-e", script]) else {
            return .failed("无法启动硬件助手安装命令。")
        }
        guard result.status == 0 else {
            return .failed("安装硬件助手失败，可能已取消管理员授权。")
        }
        return .completed("已安装硬件助手。")
    }

    func remove() -> HardwareHelperInstallOutcome {
        let command = "/bin/rm -f '\(escape(targetPath))'"
        let script = "do shell script \"\(command)\" with administrator privileges"
        guard let result = runner("/usr/bin/osascript", ["-e", script]) else {
            return .failed("无法启动硬件助手移除命令。")
        }
        guard result.status == 0 else {
            return .failed("移除硬件助手失败，可能已取消管理员授权。")
        }
        return .completed("已移除硬件助手。")
    }

    private func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "'", with: "'\\''")
    }

    nonisolated private static var defaultSourcePath: String {
        Bundle.main.bundleURL
            .appendingPathComponent("Contents/Resources/mole-hardware-helper")
            .path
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

/// F073 · 硬件助手安装、重装与移除控制器。
///
/// 管理固定 `/usr/local/libexec/mole-hardware-helper`：安装/重装/移除都需要管理员确认；
/// 重装或移除前先通过已安装助手恢复系统自动散热与正常充电，恢复失败则阻止操作；
/// 安装源缺失、授权取消与命令失败均给出固定提示，不自动下载助手。
@MainActor
final class HardwareHelperInstallerController: ObservableObject {
    static let shared = HardwareHelperInstallerController()

    @Published private(set) var isInstalled = false
    @Published private(set) var lastMessage: String?

    private let backend: HardwareHelperInstallerBackend

    init(backend: HardwareHelperInstallerBackend = ProcessHardwareHelperInstallerBackend()) {
        self.backend = backend
    }

    var sourcePath: String { backend.sourcePath }
    var targetPath: String { backend.targetPath }

    func refresh() {
        isInstalled = backend.isInstalled()
        lastMessage = nil
    }

    @discardableResult
    func install(confirmed: Bool) -> HardwareHelperInstallOutcome {
        guard confirmed else {
            let outcome = HardwareHelperInstallOutcome.blocked("尚未确认安装硬件助手（需要管理员授权）。")
            lastMessage = outcome.title
            return outcome
        }
        if isInstalled, !backend.restoreSystemDefaults() {
            let outcome = HardwareHelperInstallOutcome.failed("无法恢复系统自动散热和正常充电，已阻止重装。")
            lastMessage = outcome.title
            return outcome
        }
        let outcome = backend.install()
        isInstalled = backend.isInstalled()
        lastMessage = outcome.title
        return outcome
    }

    @discardableResult
    func remove(confirmed: Bool) -> HardwareHelperInstallOutcome {
        guard confirmed else {
            let outcome = HardwareHelperInstallOutcome.blocked("尚未确认移除硬件助手（需要管理员授权）。")
            lastMessage = outcome.title
            return outcome
        }
        if isInstalled, !backend.restoreSystemDefaults() {
            let outcome = HardwareHelperInstallOutcome.failed("无法恢复系统自动散热和正常充电，已阻止移除。")
            lastMessage = outcome.title
            return outcome
        }
        let outcome = backend.remove()
        isInstalled = backend.isInstalled()
        lastMessage = outcome.title
        return outcome
    }
}
