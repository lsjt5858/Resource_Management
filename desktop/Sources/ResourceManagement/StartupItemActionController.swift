import Combine
import Foundation
import ResourceCore

enum StartupItemAction: String, CaseIterable, Equatable, Sendable {
    case disable
    case enable
    case remove

    var title: String {
        switch self {
        case .disable: return "停用"
        case .enable: return "启用"
        case .remove: return "移到废纸篓"
        }
    }
}

enum StartupItemActionOutcome: Equatable, Sendable {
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

enum StartupItemEligibility: Equatable, Sendable {
    case allowed
    case restricted(String)

    var isAllowed: Bool {
        if case .allowed = self { return true }
        return false
    }
}

@MainActor
protocol StartupItemActionBackend: AnyObject {
    func disable(item: StartupItem) -> StartupItemActionOutcome
    func enable(item: StartupItem) -> StartupItemActionOutcome
    func remove(item: StartupItem) -> StartupItemActionOutcome
}

/// F029 · 启动项启停与移除真实控制器。
///
/// - 仅允许管理当前用户 `~/Library/LaunchAgents` 下、可解析且带合法 Label 的 plist；
/// - 本机 LaunchAgents / LaunchDaemons、损坏配置、目录外路径、异常 Label 一律受限；
/// - 停用/启用通过固定 `/bin/launchctl` 参数数组操作；移除先尝试停止服务再将配置文件移到废纸篓；
/// - 不执行配置文件引用的程序，不读取登录项数据库，不申请管理员权限。
@MainActor
final class StartupItemActionController: ObservableObject {
    static let shared = StartupItemActionController()

    @Published private(set) var outcomes: [String: StartupItemActionOutcome] = [:]

    private let backend: StartupItemActionBackend
    private let userRoot: URL

    init(
        backend: StartupItemActionBackend = ProcessStartupItemActionBackend(),
        userRoot: URL = StartupDomain.userAgent.defaultRoot
    ) {
        self.backend = backend
        self.userRoot = userRoot.standardizedFileURL
    }

    func eligibility(for item: StartupItem) -> StartupItemEligibility {
        guard item.domain == .userAgent else {
            return .restricted("仅支持当前用户 LaunchAgents；本机与系统服务需要管理员权限。")
        }
        guard item.state == .configPresent,
              let label = item.label,
              !label.isEmpty else {
            return .restricted("配置损坏或缺少 Label，不能管理。")
        }
        guard !label.contains("/"), !label.contains("\n"), !label.contains("\r"), !label.contains("..") else {
            return .restricted("Label 含有不支持的字符，不能管理。")
        }
        let path = URL(fileURLWithPath: item.plistPath).standardizedFileURL
        let rootPrefix = userRoot.path.hasSuffix("/") ? userRoot.path : userRoot.path + "/"
        guard path.isFileURL, path.path.hasPrefix(rootPrefix), path.pathExtension == "plist" else {
            return .restricted("配置文件不在当前用户 LaunchAgents 目录内，已拦截。")
        }
        return .allowed
    }

    @discardableResult
    func perform(_ action: StartupItemAction, on item: StartupItem) -> StartupItemActionOutcome {
        let eligibility = eligibility(for: item)
        guard eligibility.isAllowed else {
            if case .restricted(let reason) = eligibility {
                let outcome = StartupItemActionOutcome.restricted(reason)
                outcomes[item.id] = outcome
                return outcome
            }
            let outcome = StartupItemActionOutcome.restricted("当前启动项不支持该操作。")
            outcomes[item.id] = outcome
            return outcome
        }
        let outcome: StartupItemActionOutcome
        switch action {
        case .disable: outcome = backend.disable(item: item)
        case .enable: outcome = backend.enable(item: item)
        case .remove: outcome = backend.remove(item: item)
        }
        outcomes[item.id] = outcome
        return outcome
    }

    func outcome(for item: StartupItem) -> StartupItemActionOutcome? {
        outcomes[item.id]
    }

    func reset() {
        outcomes.removeAll()
    }
}

@MainActor
final class ProcessStartupItemActionBackend: StartupItemActionBackend {
    private let launchctlPath = "/bin/launchctl"

    func disable(item: StartupItem) -> StartupItemActionOutcome {
        guard let label = validLabel(item), isRegularFile(item.plistPath) else {
            return .failed("配置文件不存在、不是常规文件或 Label 无效，未执行停用。")
        }
        let uid = getuid()
        guard let disable = run(["disable", "gui/\(uid)/\(label)"]) else {
            return .failed("无法启动 launchctl，未执行停用。")
        }
        guard disable.status == 0 else {
            return .failed("禁止下次启动失败，请稍后重试。")
        }
        guard let bootout = run(["bootout", "gui/\(uid)/\(label)"]) else {
            return .failed("已禁止下次启动，但停止当前服务失败，请稍后重试。")
        }
        if bootout.status == 0 || Self.isNotLoadedError(bootout.stderr) {
            return .completed
        }
        return .failed("已禁止下次启动，但停止当前服务失败，请稍后重试。")
    }

    func enable(item: StartupItem) -> StartupItemActionOutcome {
        guard let label = validLabel(item), isRegularFile(item.plistPath) else {
            return .failed("配置文件不存在、不是常规文件或 Label 无效，未执行启用。")
        }
        let uid = getuid()
        guard let enable = run(["enable", "gui/\(uid)/\(label)"]) else {
            return .failed("无法启动 launchctl，未执行启用。")
        }
        guard enable.status == 0 else {
            return .failed("恢复启动许可失败，请稍后重试。")
        }
        guard let bootstrap = run(["bootstrap", "gui/\(uid)", item.plistPath]) else {
            return .failed("已恢复启动许可，但加载服务失败，请稍后重试。")
        }
        if bootstrap.status == 0 || Self.isAlreadyLoadedError(bootstrap.stderr) {
            return .completed
        }
        return .failed("已恢复启动许可，但加载服务失败，请检查配置文件。")
    }

    func remove(item: StartupItem) -> StartupItemActionOutcome {
        guard validLabel(item) != nil, isRegularFile(item.plistPath) else {
            return .failed("配置文件不存在、不是常规文件或 Label 无效，未执行移除。")
        }
        if let label = item.label {
            let uid = getuid()
            _ = run(["bootout", "gui/\(uid)/\(label)"])
        }
        do {
            try FileManager.default.trashItem(
                at: URL(fileURLWithPath: item.plistPath),
                resultingItemURL: nil
            )
            return .completed
        } catch {
            return .failed("无法移到废纸篓，请检查文件权限。")
        }
    }

    private func validLabel(_ item: StartupItem) -> String? {
        guard let label = item.label,
              !label.isEmpty,
              !label.contains("/"),
              !label.contains("\n"),
              !label.contains("\r"),
              !label.contains("..") else { return nil }
        return label
    }

    private func isRegularFile(_ path: String) -> Bool {
        guard let values = try? URL(fileURLWithPath: path).resourceValues(
            forKeys: [.isRegularFileKey, .isSymbolicLinkKey]
        ) else { return false }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }

    private static func isNotLoadedError(_ stderr: String) -> Bool {
        let text = stderr.lowercased()
        return text.contains("no such process")
            || text.contains("could not find service")
            || text.contains("service not found")
            || text.contains("not loaded")
            || text.contains("no such file or directory")
    }

    private static func isAlreadyLoadedError(_ stderr: String) -> Bool {
        let text = stderr.lowercased()
        return text.contains("already")
            || text.contains("bootstrap failed: 37")
    }

    private func run(_ arguments: [String]) -> (status: Int32, stderr: String)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchctlPath)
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
