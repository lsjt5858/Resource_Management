/// A destination in the local client's navigation. A route only proves that a
/// surface exists, never that the business actions on that surface have shipped.
public enum DesktopPage: String, CaseIterable, Identifiable, Sendable {
    case clean, mainMenu, apps, updates, startup, optimize, disk, status, ai, tools
    case preferencesGeneral, preferencesTools, preferencesMenu, network, speed, menuPanel, diagnostics, about

    public var id: String { rawValue }
    public static let primaryTabs: [Self] = [.clean, .apps, .optimize, .disk, .status]
    public static let softwareTabs: [Self] = [.apps, .updates, .startup]
    public static let settingsTabs: [Self] = [.preferencesGeneral, .preferencesTools, .preferencesMenu]
    public static let networkTabs: [Self] = [.network, .speed]

    public var title: String {
        switch self {
        case .clean: "清理"
        case .mainMenu: "主菜单"
        case .apps: "软件"
        case .updates: "软件更新"
        case .startup: "启动项"
        case .optimize: "优化"
        case .disk: "分析"
        case .status: "状态"
        case .ai: "AI 工具清理"
        case .tools: "系统工具"
        case .preferencesGeneral: "设置 · 通用"
        case .preferencesTools: "设置 · 工具"
        case .preferencesMenu: "设置 · 菜单栏"
        case .network: "网络"
        case .speed: "测速"
        case .menuPanel: "菜单栏状态面板"
        case .diagnostics: "运行诊断"
        case .about: "关于资源管理"
        }
    }

    public var primary: Self {
        switch self {
        case .apps, .updates, .startup: .apps
        case .disk: .disk
        case .optimize, .tools: .optimize
        case .status, .network, .speed, .menuPanel, .diagnostics: .status
        default: .clean
        }
    }

    /// No business implementation on this page. Navigation remains available.
    public var isPlaceholder: Bool {
        switch self {
        case .clean, .apps, .updates, .startup, .disk, .status, .mainMenu, .menuPanel, .diagnostics,
             .optimize, .network, .ai, .tools, .preferencesGeneral, .preferencesMenu, .about: false
        default: true
        }
    }

    /// Direct visual evidence, not evidence of a working feature. An entry in
    /// another screenshot's navigation is not a reference for the destination.
    public var referenceImage: String? {
        switch self {
        case .clean: "01-清理-初始页.png"
        case .mainMenu: "02-清理-主菜单.png"
        case .apps: "03-软件-已安装应用.png"
        case .optimize: "04-优化-初始页.png"
        case .disk: "05-分析-初始页.png"
        case .status: "06-状态-仪表盘.png"
        case .preferencesGeneral: "07-设置-通用.png"
        case .preferencesTools: "08-设置-工具.png"
        case .preferencesMenu: "09-设置-菜单栏.png"
        case .network: "10-网络与测速.png"
        case .menuPanel: "11-菜单栏-状态面板.png"
        default: nil
        }
    }
}
