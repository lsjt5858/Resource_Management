import AppKit
import Combine
import Foundation
import ServiceManagement

enum InterfaceLanguagePreference: String, CaseIterable, Identifiable, Equatable, Sendable {
    case system
    case zhHans
    case en

    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .zhHans: return "中文"
        case .en: return "English"
        }
    }
}

@MainActor
protocol LaunchAtLoginBackend: AnyObject {
    var guidance: String? { get }
    func isEnabled() -> Bool
    func setEnabled(_ enabled: Bool) -> Bool
}

extension LaunchAtLoginBackend { var guidance: String? { nil } }

@MainActor
final class SystemLaunchAtLoginBackend: LaunchAtLoginBackend {
    var guidance: String? {
        if Bundle.main.bundleURL.pathExtension != "app" { return "登录时自动启动需要从正式 .app 启动。" }
        switch SMAppService.mainApp.status {
        case .requiresApproval: return "请在系统设置 → 通用 → 登录项中允许本应用。"
        case .notFound: return "系统未找到当前应用，请核对安装位置。"
        default: return nil
        }
    }
    func isEnabled() -> Bool {
        SMAppService.mainApp.status == .enabled
    }

    func setEnabled(_ enabled: Bool) -> Bool {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return true
        } catch {
            return false
        }
    }
}

@MainActor
protocol DockIconBackend: AnyObject {
    func setHidden(_ hidden: Bool) -> Bool
}

@MainActor
final class SystemDockIconBackend: DockIconBackend {
    func setHidden(_ hidden: Bool) -> Bool {
        NSApp.setActivationPolicy(hidden ? .accessory : .regular)
    }
}

/// F183 / F180 · 登录自启、隐藏 Dock、界面语言与通用清理偏好。
@MainActor
final class AppControlPreferencesController: ObservableObject {
    static let shared = AppControlPreferencesController()

    @Published var language: InterfaceLanguagePreference {
        didSet {
            guard oldValue != language else { return }
            defaults.set(language.rawValue, forKey: Self.languageKey)
        }
    }
    @Published private(set) var launchAtLogin = false
    @Published private(set) var hideDockIcon = false
    @Published var showsAIEntry: Bool {
        didSet {
            guard oldValue != showsAIEntry else { return }
            defaults.set(showsAIEntry, forKey: Self.aiEntryKey)
        }
    }
    @Published var fastUninstall: Bool {
        didSet {
            guard oldValue != fastUninstall else { return }
            defaults.set(fastUninstall, forKey: Self.fastUninstallKey)
        }
    }
    @Published private(set) var lastError: String?

    private let launchBackend: LaunchAtLoginBackend
    private let dockBackend: DockIconBackend
    private let defaults: UserDefaults
    private static let languageKey = "appControl.interfaceLanguage"
    private static let hideDockKey = "appControl.hideDockIcon"
    private static let aiEntryKey = "appControl.showsAIEntry"
    private static let fastUninstallKey = "appControl.fastUninstall"

    init(
        defaults: UserDefaults = .standard,
        launchBackend: LaunchAtLoginBackend = SystemLaunchAtLoginBackend(),
        dockBackend: DockIconBackend = SystemDockIconBackend()
    ) {
        self.defaults = defaults
        self.launchBackend = launchBackend
        self.dockBackend = dockBackend
        self.language = InterfaceLanguagePreference(rawValue: defaults.string(forKey: Self.languageKey) ?? "") ?? .system
        self.launchAtLogin = launchBackend.isEnabled()
        self.hideDockIcon = defaults.bool(forKey: Self.hideDockKey)
        self.showsAIEntry = defaults.object(forKey: Self.aiEntryKey) as? Bool ?? true
        self.fastUninstall = defaults.bool(forKey: Self.fastUninstallKey)
    }

    @discardableResult
    func setLaunchAtLogin(_ enabled: Bool) -> Bool {
        guard launchBackend.setEnabled(enabled) else {
            launchAtLogin = launchBackend.isEnabled()
            lastError = launchBackend.guidance ?? "无法更新登录时自动启动设置，请检查系统登录项。"
            return false
        }
        launchAtLogin = launchBackend.isEnabled()
        guard launchAtLogin == enabled else {
            lastError = launchBackend.guidance ?? "登录时自动启动尚未生效，请到系统登录项确认。"; return false
        }
        lastError = nil
        return true
    }

    @discardableResult
    func setHideDockIcon(_ hidden: Bool) -> Bool {
        guard dockBackend.setHidden(hidden) else {
            lastError = "无法更新程序坞图标显示。"
            return false
        }
        hideDockIcon = hidden
        defaults.set(hidden, forKey: Self.hideDockKey)
        lastError = nil
        return true
    }

    func restoreDockOnLaunch() { _ = setHideDockIcon(hideDockIcon) }

    func refreshLaunchAtLogin() {
        launchAtLogin = launchBackend.isEnabled()
        lastError = launchBackend.guidance
    }
}
