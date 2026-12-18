import Combine
import Foundation
import ResourceCore

@MainActor
protocol DesktopVisibilityBackend: AnyObject {
    func readBool(domain: String, key: String) -> Bool?
    func writeBool(domain: String, key: String, value: Bool) -> Bool
    func restartFinder() -> Bool
}

/// F062 · 隐藏桌面图标和小组件的真实控制器。
///
/// - 图标：`com.apple.finder CreateDesktop`；小组件：`com.apple.WindowManager StandardHideWidgets`；
/// - 隐藏前读取并持久化原始值，恢复时写回原始值并重启访达；
/// - 写入或重启失败时回滚已写设置并提示错误；不删除任何桌面文件；
/// - 恢复后清除备份，重复隐藏/恢复幂等。
@MainActor
final class DesktopVisibilityController: ObservableObject {
    static let shared = DesktopVisibilityController()

    static let finderDomain = "com.apple.finder"
    static let finderKey = "CreateDesktop"
    static let windowManagerDomain = "com.apple.WindowManager"
    static let widgetsKey = "StandardHideWidgets"

    @Published private(set) var isHidden = false
    @Published private(set) var lastError: String?

    private let backend: DesktopVisibilityBackend
    private let defaults: UserDefaults

    private let backupPresentKey = "desktopVisibility.backup.present"
    private let backupIconsKey = "desktopVisibility.backup.iconsHidden"
    private let backupWidgetsKey = "desktopVisibility.backup.widgetsHidden"

    init(
        backend: DesktopVisibilityBackend = DefaultsDesktopVisibilityBackend(),
        defaults: UserDefaults = .standard
    ) {
        self.backend = backend
        self.defaults = defaults
        refreshState()
    }

    /// 读取当前实际状态（图标与小组件都隐藏才算隐藏）。
    func refreshState() {
        let iconsHidden = backend.readBool(
            domain: Self.finderDomain,
            key: Self.finderKey
        ) == false
        let widgetsHidden = backend.readBool(
            domain: Self.windowManagerDomain,
            key: Self.widgetsKey
        ) == true
        isHidden = iconsHidden && widgetsHidden
    }

    @discardableResult
    func hide() -> Bool {
        guard !isHidden else { return false }
        let originalIconsHidden = backend.readBool(
            domain: Self.finderDomain,
            key: Self.finderKey
        ) == false
        let originalWidgetsHidden = backend.readBool(
            domain: Self.windowManagerDomain,
            key: Self.widgetsKey
        ) == true
        defaults.set(originalIconsHidden, forKey: backupIconsKey)
        defaults.set(originalWidgetsHidden, forKey: backupWidgetsKey)
        defaults.set(true, forKey: backupPresentKey)

        let iconsWritten = backend.writeBool(
            domain: Self.finderDomain,
            key: Self.finderKey,
            value: false
        )
        let widgetsWritten = backend.writeBool(
            domain: Self.windowManagerDomain,
            key: Self.widgetsKey,
            value: true
        )
        guard iconsWritten, widgetsWritten else {
            rollbackToBackup(restart: false)
            refreshState()
            lastError = "无法写入桌面显示设置，已回滚。"
            return false
        }
        guard backend.restartFinder() else {
            rollbackToBackup(restart: true)
            refreshState()
            lastError = "无法重启访达以应用桌面隐藏，已回滚。"
            return false
        }
        isHidden = true
        lastError = nil
        return true
    }

    @discardableResult
    func restore() -> Bool {
        guard isHidden || defaults.bool(forKey: backupPresentKey) else { return false }
        let originalIconsHidden = defaults.bool(forKey: backupIconsKey)
        let originalWidgetsHidden = defaults.bool(forKey: backupWidgetsKey)
        let iconsWritten = backend.writeBool(
            domain: Self.finderDomain,
            key: Self.finderKey,
            value: !originalIconsHidden
        )
        let widgetsWritten = backend.writeBool(
            domain: Self.windowManagerDomain,
            key: Self.widgetsKey,
            value: originalWidgetsHidden
        )
        guard iconsWritten, widgetsWritten else {
            refreshState()
            lastError = "无法恢复桌面显示设置，保留当前显示状态。"
            return false
        }
        guard backend.restartFinder() else {
            refreshState()
            lastError = "无法重启访达以恢复桌面显示，请稍后重试。"
            return false
        }
        clearBackup()
        isHidden = false
        lastError = nil
        return true
    }

    private func rollbackToBackup(restart: Bool) {
        let originalIconsHidden = defaults.bool(forKey: backupIconsKey)
        let originalWidgetsHidden = defaults.bool(forKey: backupWidgetsKey)
        _ = backend.writeBool(
            domain: Self.finderDomain,
            key: Self.finderKey,
            value: !originalIconsHidden
        )
        _ = backend.writeBool(
            domain: Self.windowManagerDomain,
            key: Self.widgetsKey,
            value: originalWidgetsHidden
        )
        if restart { _ = backend.restartFinder() }
        clearBackup()
    }

    private func clearBackup() {
        defaults.removeObject(forKey: backupIconsKey)
        defaults.removeObject(forKey: backupWidgetsKey)
        defaults.removeObject(forKey: backupPresentKey)
    }
}

/// 真实后端：只调用固定的 `/usr/bin/defaults` 与 `/usr/bin/killall Finder`，不经过 shell。
@MainActor
final class DefaultsDesktopVisibilityBackend: DesktopVisibilityBackend {
    private let defaultsPath = "/usr/bin/defaults"
    private let killallPath = "/usr/bin/killall"

    func readBool(domain: String, key: String) -> Bool? {
        guard let output = run(
            executable: defaultsPath,
            arguments: ["read", domain, key]
        ), output.status == 0 else { return nil }
        let text = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text == "1" || text == "true" || text == "yes" { return true }
        if text == "0" || text == "false" || text == "no" { return false }
        return nil
    }

    func writeBool(domain: String, key: String, value: Bool) -> Bool {
        guard let result = run(
            executable: defaultsPath,
            arguments: ["write", domain, key, "-bool", value ? "true" : "false"]
        ) else { return false }
        return result.status == 0
    }

    func restartFinder() -> Bool {
        guard let result = run(
            executable: killallPath,
            arguments: ["Finder"]
        ) else { return false }
        // Finder 可能本身未运行：没有匹配进程也视为“下次启动生效”。
        if result.status == 0 { return true }
        return result.stderr.localizedCaseInsensitiveContains("No matching processes")
    }

    private func run(executable: String, arguments: [String]) -> (status: Int32, stdout: String, stderr: String)? {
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
}
