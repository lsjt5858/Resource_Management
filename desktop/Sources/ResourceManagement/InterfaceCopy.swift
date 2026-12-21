import SwiftUI

extension InterfaceLanguagePreference {
    var locale: Locale {
        switch self { case .system: .autoupdatingCurrent; case .zhHans: Locale(identifier: "zh-Hans"); case .en: Locale(identifier: "en") }
    }
}

/// Keep dynamic Chinese tool output intact; translate the shell without changing stored route IDs or keys.
enum InterfaceCopy {
    static func text(_ key: String, locale: Locale) -> String {
        locale.language.languageCode?.identifier == "en" ? english[key] ?? key : key
    }
    static let english = [
        "清理":"Clean", "软件":"Apps", "优化":"Optimize", "分析":"Analyze", "状态":"Status", "主菜单":"Main menu",
        "软件更新":"Updates", "启动项":"Startup", "AI 工具清理":"AI cleanup", "系统工具":"System Tools", "网络":"Network", "测速":"Speed test",
        "菜单栏状态面板":"Menu bar panel", "运行诊断":"Diagnostics", "关于资源管理":"About Resource Management",
        "通用":"General", "工具":"Tools", "菜单栏":"Menu Bar", "设置 · 通用":"Settings · General", "设置 · 工具":"Settings · Tools", "设置 · 菜单栏":"Settings · Menu Bar",
        "App 偏好":"App Preferences", "界面语言":"Interface language", "登录时自动启动":"Open at login", "隐藏程序坞图标":"Hide Dock icon",
        "⌘Q 仅关闭窗口":"⌘Q closes the window only", "主窗口快捷键":"Main window shortcut", "显示 AI 工具清理与维护入口":"Show AI cleanup on Home",
        "缓存删除方式":"Cache removal method", "快速卸载模式":"Fast uninstall", "不清理的项目":"Cleanup exclusions", "更新与许可证":"Updates and License",
        "许可证":"License", "接收测试版更新":"Receive beta updates", "跟随系统":"System default", "中文":"简体中文", "配置":"Configure", "查看":"View", "管理":"Manage",
        "系统权限":"System permissions", "辅助功能":"Accessibility", "完全磁盘访问":"Full Disk Access", "Finder 自动化":"Finder Automation", "App 管理":"App Management", "管理员权限":"Administrator approval",
        "重新检查":"Check again", "请求授权":"Request access", "打开系统设置":"Open System Settings", "已授予":"Granted", "未授予":"Not granted", "未确认":"Undetermined", "未核验":"Not verified",
        "扫描 Mac":"Scan Mac", "扫描 AI 数据":"Scan AI data", "扫描项目…":"Scan project…", "废纸篓与快照检查…":"Trash and snapshots…", "排除规则…":"Exclusions…", "AI 数据审查…":"Review AI data…", "选择目录并盘点…":"Choose folder…",
        "查看本机可读取的应用缓存、浏览器缓存、日志和开发缓存。":"Review readable app, browser, log and developer caches.", "按工具盘点本机 AI 数据，不读取会话正文。":"Inspect AI storage by tool without reading conversation content.",
        "主导航和通用设置支持中英文，即时生效；未翻译的工具内容保留中文":"Navigation and preferences update immediately. Untranslated tool content remains in Chinese.",
        "通过系统登录项注册本应用，登录后自动可用":"Register this app as a macOS login item.", "隐藏后仅保留菜单栏/窗口入口，可通过本设置恢复":"Remove the Dock icon. You can restore it here.",
        "默认关闭。开启后 ⌘Q 只关闭当前窗口，应用不退出，可从 Dock 重新打开；退出请使用「资源管理 → 退出资源管理」菜单。":"When enabled, ⌘Q closes the window. Use the app menu to quit.",
        "在设置 › 工具的「全局快捷键」中配置，可在任意 App 中显示主窗口":"Configure a global shortcut in Settings › Tools.", "控制清理首页是否显示「AI 工具清理与维护」入口":"Show or hide the AI mode on the Clean home screen.",
        "仅影响清理页缓存，卸载内容仍移到废纸篓；清理执行尚未接入，仅保存偏好":"Stores the cache preference only. Uninstalled items still go to Trash.",
        "批量卸载跳过结果动画，直接在对应应用行显示结果；仍需逐项确认":"Show each batch uninstall result inline without animation. Confirmation is still required.",
        "清理时将跳过这些项目":"Skip these items during cleanup.", "自用版不接入购买、试用或许可证设备管理":"This local build has no purchase or device licensing flow.",
        "检查更新时包含预发布版本；仅打开上游发布页，不自动安装":"Include prereleases when checking for desktop updates. No automatic installation."
    ]
}
struct InterfaceText: View {
    let key: String
    @Environment(\.locale) private var locale
    init(_ key: String) { self.key = key }
    var body: some View { Text(verbatim: InterfaceCopy.text(key, locale: locale)) }
}
