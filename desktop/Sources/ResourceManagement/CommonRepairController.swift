import AppKit
import Combine
import Foundation

@MainActor
protocol CommonRepairBackend: AnyObject {
    func refreshInputMethod() -> CommonRepairController.Outcome
    func refreshNotificationCenter() -> CommonRepairController.Outcome
    func refreshSpotlight() -> CommonRepairController.Outcome
    func clearClipboard() -> CommonRepairController.Outcome
}

/// F043 · 常见故障定向修复真实控制器。
///
/// - 刷新输入法切换：重启用户级 `TextInputMenuAgent` 与 `TextInputSwitcher`；
/// - 刷新通知中心：重启 `NotificationCenter`；刷新 Spotlight：重启 `Spotlight`；
/// - 通用剪贴板：清空系统剪贴板（需界面确认），不等同于清除个人文档；
/// - 只调用固定 `/usr/bin/killall` 参数数组与 `NSPasteboard`，不经过 shell，不申请管理员权限。
@MainActor
final class CommonRepairController: ObservableObject {
    static let shared = CommonRepairController()

    enum RepairAction: String, CaseIterable, Identifiable, Equatable, Sendable {
        case inputMethod
        case notificationCenter
        case spotlight
        case clipboard

        var id: String { rawValue }

        var title: String {
            switch self {
            case .inputMethod: return "刷新输入法切换"
            case .notificationCenter: return "刷新通知中心"
            case .spotlight: return "刷新 Spotlight"
            case .clipboard: return "清空系统剪贴板"
            }
        }

        var detail: String {
            switch self {
            case .inputMethod: return "重启输入法菜单与切换代理，不影响输入法与文稿。"
            case .notificationCenter: return "重启通知中心界面进程，通知数据库与历史不被删除。"
            case .spotlight: return "重启 Spotlight 搜索界面进程，不重建索引或删除文件。"
            case .clipboard: return "清空通用剪贴板当前内容，不等同于清除个人文档。"
            }
        }
    }

    enum Outcome: Equatable, Sendable {
        case completed
        case skipped(String)
        case failed(String)

        var title: String {
            switch self {
            case .completed: return "已完成"
            case .skipped(let reason): return "跳过：\(reason)"
            case .failed(let reason): return "失败：\(reason)"
            }
        }
    }

    @Published private(set) var outcomes: [RepairAction: Outcome] = [:]

    private let backend: CommonRepairBackend

    init(backend: CommonRepairBackend = ProcessCommonRepairBackend()) {
        self.backend = backend
    }

    @discardableResult
    func run(_ action: RepairAction) -> Outcome {
        let outcome: Outcome
        switch action {
        case .inputMethod: outcome = backend.refreshInputMethod()
        case .notificationCenter: outcome = backend.refreshNotificationCenter()
        case .spotlight: outcome = backend.refreshSpotlight()
        case .clipboard: outcome = backend.clearClipboard()
        }
        outcomes[action] = outcome
        return outcome
    }

    func outcome(for action: RepairAction) -> Outcome? {
        outcomes[action]
    }

    func reset() {
        outcomes.removeAll()
    }
}

@MainActor
final class ProcessCommonRepairBackend: CommonRepairBackend {
    private let killallPath = "/usr/bin/killall"

    func refreshInputMethod() -> CommonRepairController.Outcome {
        let menu = restartProcess(named: "TextInputMenuAgent")
        let switcher = restartProcess(named: "TextInputSwitcher")
        if case .failed = menu { return menu }
        if case .failed = switcher { return switcher }
        if menu == .completed || switcher == .completed { return .completed }
        return .skipped("输入法相关进程未运行，无需刷新")
    }

    func refreshNotificationCenter() -> CommonRepairController.Outcome {
        restartProcess(named: "NotificationCenter")
    }

    func refreshSpotlight() -> CommonRepairController.Outcome {
        restartProcess(named: "Spotlight")
    }

    func clearClipboard() -> CommonRepairController.Outcome {
        NSPasteboard.general.clearContents()
        return .completed
    }

    private func restartProcess(named name: String) -> CommonRepairController.Outcome {
        guard let result = runKillall(name) else {
            return .failed("无法启动系统命令，未执行刷新。")
        }
        if result.status == 0 { return .completed }
        if result.stderr.localizedCaseInsensitiveContains("No matching processes") {
            return .skipped("相关进程未运行，无需刷新")
        }
        return .failed("刷新 \(name) 失败，请稍后重试。")
    }

    private func runKillall(_ name: String) -> (status: Int32, stderr: String)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: killallPath)
        process.arguments = [name]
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
