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
                        statusPanelSettings
                        StatusAlertSettingsF070(preview: preview)
                        if let statusNotifications { StatusNotificationSettingsF070(coordinator: statusNotifications) }
                    } else if active == .preferencesGeneral {
                        PermissionStatusF074View(preview: preview)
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
                    Text(SettingsAuxiliaryView.shortTitle(tab))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("route.\(tab.rawValue)")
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
             ? "面板和提醒偏好只应用于本窗口中的页面。标为「未接入」的选项尚不可用。"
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
            Text(heading)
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
                Text(row.title).font(.body.weight(.medium))
                Text(row.description).font(.caption).foregroundStyle(.secondary)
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
            SettingsRow(title: "界面语言", description: "跟随系统 中文，修改后重启本工具生效", control: .unconfiguredMenu),
            SettingsRow(title: "登录时自动启动", description: "登录后菜单栏工具随时可用（未接入，不代表当前已开启）", control: .unconfiguredToggle),
            SettingsRow(title: "隐藏程序坞图标", description: "关闭主窗口后，程序坞里不再显示本工具", control: .unconfiguredToggle),
            SettingsRow(title: "⌘Q 仅关闭窗口", description: "默认关闭。开启后 ⌘Q 只关闭当前窗口，应用不退出，可从 Dock 重新打开；退出请使用「资源管理 → 退出资源管理」菜单。其他后台与登录项偏好仍未接入。", control: .appQuitWindowToggle),
            SettingsRow(title: "主窗口快捷键", description: "在任意 App 中显示主窗口，保留当前页面", control: .unconfiguredMenu)
        ]),
        SettingsSection(heading: "清理", rows: [
            SettingsRow(title: "显示 AI 工具清理与维护入口", description: "在清理页查看 AI 工具的缓存、旧版本和闲置数据", control: .unconfiguredToggle),
            SettingsRow(title: "缓存删除方式", description: "仅影响清理页缓存，卸载内容仍移到废纸篓；清理执行尚未接入，仅保存偏好", control: .cacheRemovalMenu),
            SettingsRow(title: "快速卸载模式", description: "跳过完成动画，直接在列表中显示结果", control: .unconfiguredToggle),
            SettingsRow(title: "不清理的项目", description: "清理时将跳过这些项目", control: .manageExclusions)
        ]),
        SettingsSection(heading: "更新与许可证", rows: [
            SettingsRow(title: "许可证", description: "自用版不接入购买、试用或许可证设备管理", control: .unconfiguredAction),
            SettingsRow(title: "接收测试版更新", description: "提前体验新功能，可能不够稳定", control: .unconfiguredToggle)
        ])
    ]

    static let toolsSections: [SettingsSection] = [
        SettingsSection(heading: "应用工具", rows: [
            SettingsRow(title: "系统工具", description: "查看应用内已有的只读系统工具", control: .navigation(.tools, label: "打开"))
        ]),
        SettingsSection(heading: "保持常亮", rows: [
            SettingsRow(title: "常亮模式", description: "合盖后屏幕不熄灭，任务继续运行", control: .unconfiguredMenu),
            SettingsRow(title: "显示常亮图标", description: "常亮开启时在菜单栏显示咖啡杯图标", control: .unconfiguredToggle),
            SettingsRow(title: "保持常亮快捷键", description: "在任意 App 中开启或关闭保持常亮", control: .unconfiguredMenu)
        ]),
        SettingsSection(heading: "清洁屏幕", rows: [
            SettingsRow(title: "清洁屏幕时长", description: "选择自动退出时间，也可用快捷键提前结束", control: .unconfiguredMenu),
            SettingsRow(title: "清洁屏幕快捷键", description: "在任意 App 中进入或退出清洁屏幕", control: .unconfiguredMenu),
            SettingsRow(title: "清洁屏幕辅助功能权限", description: "清洁屏幕时拦截亮度、音量等按键，退出后恢复", control: .unconfiguredAction)
        ]),
        SettingsSection(heading: "桌面与访达", rows: [
            SettingsRow(title: "隐藏桌面快捷键", description: "在任意 App 中隐藏或显示桌面上的文件和小组件", control: .unconfiguredMenu),
            SettingsRow(title: "外接显示器快捷键", description: "关闭或开启外接显示器，供电不断开", control: .unconfiguredMenu),
            SettingsRow(title: "访达剪切", description: "让你的 Mac 支持使用 ⌘X 直接剪切，再按 ⌘V 来移动文件", control: .unconfiguredToggle),
            SettingsRow(title: "外屏亮度与音量", description: "亮度随指针切换外屏，音量随当前外屏音频输出", control: .unconfiguredToggle)
        ]),
        SettingsSection(heading: "电池", rows: [
            SettingsRow(title: "电池充电保护", description: "接近 80% 时暂停充电，适合长期插电使用", control: .unconfiguredToggle)
        ]),
        SettingsSection(heading: "硬件访问", rows: [
            SettingsRow(title: "降温后自动结束风扇加速", description: "温度回落后交由系统自动调节", control: .unconfiguredToggle),
            SettingsRow(title: "风扇降温快捷键", description: "切换风扇降温与自动控制", control: .unconfiguredMenu),
            SettingsRow(title: "风扇与充电助手", description: "调节风扇转速和充电上限，安装时需要管理员确认", control: .unconfiguredAction)
        ])
    ]

    static let menuSections: [SettingsSection] = [
        SettingsSection(heading: "显示", rows: [
            SettingsRow(title: "在菜单栏显示本工具", description: "查看 Mac 状态，快速使用常亮和清洁屏幕（未接入，不代表当前已驻留菜单栏）", control: .unconfiguredToggle),
            SettingsRow(title: "菜单栏显示内容", description: "选择图标、仅网速、运行数据或图标与数据", control: .unconfiguredMenu),
            SettingsRow(title: "菜单栏形象", description: "形象选项与第三方动画致谢暂无参考图，仅占位", control: .unconfiguredMenu)
        ]),
        SettingsSection(heading: "交互", rows: [
            SettingsRow(title: "交换左右键操作", description: "左键打开快捷菜单，右键打开状态面板", control: .unconfiguredToggle),
            SettingsRow(title: "菜单栏面板快捷键", description: "在任意 App 中显示或收起状态面板", control: .unconfiguredMenu)
        ]),
        SettingsSection(heading: "提醒", rows: [
            SettingsRow(title: "摄像头麦克风提醒", description: "App 开始使用摄像头或麦克风时提醒，可在通知中单独关闭", control: .unconfiguredToggle)
        ])
    ]
}
