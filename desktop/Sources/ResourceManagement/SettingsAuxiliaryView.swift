import ResourceCore
import SwiftUI

/// Settings tabs 通用 / 工具 / 菜单栏, laid out after reference images 07–09.
/// Reference-only controls stay neutral; the in-app panel uses local preferences.
struct SettingsAuxiliaryView: View {
    let active: DesktopPage
    let navigate: (DesktopPage) -> Void
    var preview = false
    var statusNotifications: StatusNotificationCoordinatorF070? = nil
    var openExclusions: (() -> Void)? = nil

    @AppStorage(MenuPanelCustomization.preferenceKey) private var customization = MenuPanelCustomization.standard

    private var tabs: [DesktopPage] { DesktopPage.settingsTabs }

    private let panelWidth: CGFloat = 600

    var body: some View {
        ScrollView {
            VStack {
                VStack(alignment: .leading, spacing: 20) {
                    tabStrip
                    if active == .preferencesMenu {
                        MenuBarStatusSettingsView(preview: preview)
                        statusPanelSettings
                        StatusAlertSettingsF070(preview: preview)
                        if let statusNotifications { StatusNotificationSettingsF070(coordinator: statusNotifications) }
                    } else if active == .preferencesGeneral {
                        PermissionStatusF074View(preview: preview)
                    } else if active == .preferencesTools {
                        VStack(alignment: .leading, spacing: 16) {
                            GlobalShortcutSettingsView(preview: preview)
                            FinderCutMoveSettingsView(preview: preview)
                            MenuBarRunnerSettingsView(preview: preview)
                            HardwareHelperInstallView(preview: preview)
                        }
                    }
                    ForEach(sections, id: \.heading) { section in
                        SettingsSectionView(heading: section.heading, rows: section.rows, navigate: navigate,
                                            openExclusions: preview ? nil : openExclusions, preview: preview)
                    }
                    footnote
                }
                .padding(24)
                .frame(maxWidth: panelWidth)
                .background(RoundedRectangle(cornerRadius: 16).fill(.quaternary))
            }
            .frame(maxWidth: .infinity)
            .padding(24)
        }
    }

    private var statusPanelSettings: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("应用内状态面板")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("打开状态面板") { navigate(.menuPanel) }
                    .accessibilityIdentifier("route.menuPanel")
            }
            Toggle("自定义状态面板", isOn: $customization.isEnabled)
                .accessibilityIdentifier("statusPanel.customization.enabled")
            if customization.isEnabled {
                Picker("布局", selection: $customization.layout) {
                    ForEach(MenuPanelCustomization.Layout.allCases, id: \.self) { layout in
                        Text(layout.title).tag(layout)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("statusPanel.customization.layout")
                Text("选择 1–\(MenuPanelCustomization.selectionLimit) 个指标，按勾选顺序显示。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(MenuPanelCustomization.Indicator.allCases, id: \.self) { indicator in
                    Toggle(indicator.title, isOn: Binding(
                        get: { customization.indicators.contains(indicator) },
                        set: { selected in
                            guard selected != customization.indicators.contains(indicator) else { return }
                            customization.toggle(indicator)
                        }
                    ))
                    .disabled(!customization.canToggle(indicator))
                    .accessibilityIdentifier("statusPanel.customization.indicator.\(indicator.rawValue)")
                }
            }
        }
    }

    private var tabStrip: some View {
        HStack(spacing: 8) {
            ForEach(tabs, id: \.self) { tab in
                Button {
                    navigate(tab)
                } label: {
                    InterfaceText(SettingsAuxiliaryView.shortTitle(tab))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("route.\(tab.rawValue)")
                .accessibilityLabel(DashboardKeyboardF077.accessibilityLabel(for: tab))
                .accessibilityHint("左右方向键切换设置标签")
                .accessibilityAddTraits(tab == active ? .isSelected : [])
                .modifier(SiblingNavigation(tab: tab, active: active, group: tabs, navigate: navigate))
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(tab == active ? Color.primary.opacity(0.12) : Color.clear)
                )
                .foregroundStyle(tab == active ? Color.primary : Color.secondary)
            }
            Spacer()
        }
    }

    private var footnote: some View {
        Text(active == .preferencesMenu
             ? "菜单栏驻留及已开启的系统通知在应用运行期间生效。标为「未接入」的选项尚不可用。"
             : "标为「未接入」的选项仅用于保留参考图中的分组和条目。")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private var sections: [SettingsSection] {
        switch active {
        case .preferencesGeneral: Self.generalSections
        case .preferencesTools: Self.toolsSections
        case .preferencesMenu: Self.menuSections
        default: []
        }
    }

    static func shortTitle(_ page: DesktopPage) -> String {
        switch page {
        case .preferencesGeneral: "通用"
        case .preferencesTools: "工具"
        case .preferencesMenu: "菜单栏"
        default: page.title
        }
    }
}

struct SettingsSection {
    let heading: String
    let rows: [SettingsRow]
}

struct SettingsRow: Identifiable {
    let id = UUID()
    let title: String
    let description: String
    let control: Control

    func performNavigation(_ navigate: (DesktopPage) -> Void) {
        if case .navigation(let destination, _) = control { navigate(destination) }
    }

    func performRuleManagement(_ openExclusions: (() -> Void)?) {
        if case .manageExclusions = control { openExclusions?() }
    }

    enum Control {
        /// A preference toggle with no persisted state; rendered as a neutral
        /// placeholder instead of an on/off value.
        case unconfiguredToggle
        /// Local app behavior preference persisted through AppBehaviorPreferences.
        case appQuitWindowToggle
        case interfaceLanguage
        case launchAtLogin
        case hideDockIcon
        case showsAIEntry
        case fastUninstall
        case betaUpdates
        /// Local cache removal destination preference persisted in UserDefaults.
        case cacheRemovalMenu
        /// A preference menu with no persisted selection; placeholder only.
        case unconfiguredMenu
        /// A button that would open system settings, a manager or a license
        /// flow; disabled because no such action ships in this read-only pass.
        case unconfiguredAction
        /// Jumps back to a surface already hosted by the main dashboard.
        case navigation(DesktopPage, label: String)
        case manageExclusions
    }
}

private struct SettingsSectionView: View {
    let heading: String
    let rows: [SettingsRow]
    let navigate: (DesktopPage) -> Void
    let openExclusions: (() -> Void)?
    let preview: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            InterfaceText(heading)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.bottom, 4)
            ForEach(rows) { row in
                SettingsRowView(row: row, navigate: navigate, openExclusions: openExclusions, preview: preview)
                if row.id != rows.last?.id {
                    Divider().opacity(0.4)
                }
            }
        }
    }
}

private struct SettingsRowView: View {
    let row: SettingsRow
    let navigate: (DesktopPage) -> Void
    let openExclusions: (() -> Void)?
    let preview: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                InterfaceText(row.title).font(.body.weight(.medium))
                InterfaceText(row.description).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 16)
            trailing
        }
        .padding(.vertical, 10)
    }

    @ViewBuilder private var trailing: some View {
        switch row.control {
        case .unconfiguredToggle, .unconfiguredMenu:
            placeholderCapsule("未接入")
        case .appQuitWindowToggle:
            AppQuitWindowToggle(preview: preview)
        case .interfaceLanguage:
            InterfaceLanguageControl(preview: preview)
        case .launchAtLogin:
            LaunchAtLoginToggle(preview: preview)
        case .hideDockIcon:
            HideDockIconToggle(preview: preview)
        case .showsAIEntry:
            ShowsAIEntryToggle(preview: preview)
        case .fastUninstall:
            FastUninstallToggle(preview: preview)
        case .betaUpdates:
            BetaUpdatesToggle(preview: preview)
        case .cacheRemovalMenu:
            CacheRemovalMenuControl(preview: preview)
        case .unconfiguredAction:
            Button("未接入") { }
                .disabled(true)
                .buttonStyle(.bordered)
                .controlSize(.small)
        case .navigation(let destination, let label):
            Button(label) { row.performNavigation(navigate) }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("route.\(destination.rawValue)")
        case .manageExclusions:
            Button("管理") { row.performRuleManagement(openExclusions) }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(openExclusions == nil)
                .accessibilityIdentifier("settings.manageExclusions")
        }
    }

    private func placeholderCapsule(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Capsule().strokeBorder(.secondary.opacity(0.3)))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(row.title)：\(text)")
    }
}

private struct AppQuitWindowToggle: View {
    let preview: Bool

    var body: some View {
        if preview {
            AppQuitWindowToggleControl(isOn: .constant(AppBehaviorPreferences.defaultQuitClosesWindow), disabled: true)
        } else {
            LiveAppQuitWindowToggle()
        }
    }
}

private struct LiveAppQuitWindowToggle: View {
    @AppStorage(AppBehaviorPreferences.quitClosesWindowKey)
    private var quitClosesWindow = AppBehaviorPreferences.defaultQuitClosesWindow

    var body: some View {
        AppQuitWindowToggleControl(isOn: $quitClosesWindow, disabled: false)
    }
}

private struct AppQuitWindowToggleControl: View {
    @Binding var isOn: Bool
    let disabled: Bool

    var body: some View {
        Toggle("⌘Q 仅关闭窗口", isOn: $isOn)
            .toggleStyle(.switch)
            .labelsHidden()
            .disabled(disabled)
            .accessibilityLabel("⌘Q 仅关闭窗口")
            .accessibilityIdentifier("settings.quitClosesWindow")
    }
}

/// F005 · 缓存删除去向偏好：只保存选择并显示范围说明，清理执行尚未接入。
private struct CacheRemovalMenuControl: View {
    let preview: Bool
    @AppStorage(CacheRemovalPreference.preferenceKey)
    private var rawValue = CacheRemovalPreference.defaultDestination.rawValue

    var body: some View {
        let selection = Binding<CacheRemovalDestination>(
            get: { CacheRemovalPreference.destination(from: rawValue) },
            set: { rawValue = $0.rawValue }
        )
        VStack(alignment: .trailing, spacing: 4) {
            Picker("缓存删除方式", selection: selection) {
                ForEach(CacheRemovalDestination.allCases, id: \.self) { destination in
                    Text(destination.title).tag(destination)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .disabled(preview)
            .accessibilityIdentifier("settings.cacheRemovalDestination")
            Text(CacheRemovalPreference.scopeNote)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 220, alignment: .trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Reference layouts (grouping and wording only; no live values)

extension SettingsAuxiliaryView {
    static let generalSections: [SettingsSection] = [
        SettingsSection(heading: "App 偏好", rows: [
            SettingsRow(title: "界面语言", description: "主导航和通用设置支持中英文，即时生效；未翻译的工具内容保留中文", control: .interfaceLanguage),
            SettingsRow(title: "登录时自动启动", description: "通过系统登录项注册本应用，登录后自动可用", control: .launchAtLogin),
            SettingsRow(title: "隐藏程序坞图标", description: "隐藏后仅保留菜单栏/窗口入口，可通过本设置恢复", control: .hideDockIcon),
            SettingsRow(title: "⌘Q 仅关闭窗口", description: "默认关闭。开启后 ⌘Q 只关闭当前窗口，应用不退出，可从 Dock 重新打开；退出请使用「资源管理 → 退出资源管理」菜单。", control: .appQuitWindowToggle),
            SettingsRow(title: "主窗口快捷键", description: "在设置 › 工具的「全局快捷键」中配置，可在任意 App 中显示主窗口", control: .navigation(.preferencesTools, label: "配置"))
        ]),
        SettingsSection(heading: "清理", rows: [
            SettingsRow(title: "显示 AI 工具清理与维护入口", description: "控制清理首页是否显示「AI 工具清理与维护」入口", control: .showsAIEntry),
            SettingsRow(title: "缓存删除方式", description: "仅影响清理页缓存，卸载内容仍移到废纸篓；清理执行尚未接入，仅保存偏好", control: .cacheRemovalMenu),
            SettingsRow(title: "快速卸载模式", description: "批量卸载跳过结果动画，直接在对应应用行显示结果；仍需逐项确认", control: .fastUninstall),
            SettingsRow(title: "不清理的项目", description: "清理时将跳过这些项目", control: .manageExclusions)
        ]),
        SettingsSection(heading: "更新与许可证", rows: [
            SettingsRow(title: "许可证", description: "自用版不接入购买、试用或许可证设备管理", control: .navigation(.about, label: "查看")),
            SettingsRow(title: "接收测试版更新", description: "检查更新时包含预发布版本；仅打开上游发布页，不自动安装", control: .betaUpdates)
        ])
    ]

    static let toolsSections: [SettingsSection] = [
        SettingsSection(heading: "应用工具", rows: [
            SettingsRow(title: "系统工具", description: "打开系统工具页配置保持常亮、清洁屏幕、外屏、电池、风扇与硬件助手", control: .navigation(.tools, label: "打开"))
        ]),
        SettingsSection(heading: "保持常亮与清洁屏幕", rows: [
            SettingsRow(title: "常亮模式、时长与咖啡杯指示", description: "在系统工具中配置保持目标、时长与低电量/过热暂停", control: .navigation(.tools, label: "打开系统工具")),
            SettingsRow(title: "清洁屏幕时长与辅助功能权限", description: "在系统工具中配置退出方式并检查特殊键拦截权限", control: .navigation(.tools, label: "打开系统工具"))
        ]),
        SettingsSection(heading: "桌面与访达", rows: [
            SettingsRow(title: "外屏亮度与音量、桌面显示与 Finder 剪切移动", description: "在系统工具中配置外屏媒体键、桌面隐藏与访达剪切移动", control: .navigation(.tools, label: "打开系统工具"))
        ]),
        SettingsSection(heading: "电池与硬件访问", rows: [
            SettingsRow(title: "电池充电保护、风扇降温与硬件助手", description: "在系统工具中配置充电上限、风扇档位与硬件助手安装", control: .navigation(.tools, label: "打开系统工具"))
        ])
    ]

    static let menuSections: [SettingsSection] = [
        SettingsSection(heading: "显示", rows: [
            SettingsRow(title: "菜单栏形象", description: "在设置 › 工具中配置随 CPU 变化的菜单栏动画形象", control: .navigation(.preferencesTools, label: "配置"))
        ]),
        SettingsSection(heading: "交互", rows: [
            SettingsRow(title: "菜单栏状态面板", description: "查看应用内状态面板与自定义指标", control: .navigation(.menuPanel, label: "打开状态面板"))
        ]),
        SettingsSection(heading: "提醒", rows: [
            SettingsRow(title: "摄像头麦克风提醒", description: "在系统工具中开启设备监测与系统通知", control: .navigation(.tools, label: "打开系统工具"))
        ])
    ]
}
