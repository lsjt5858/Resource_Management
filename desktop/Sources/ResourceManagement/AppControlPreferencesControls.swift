import AppKit
import SwiftUI

struct InterfaceLanguageControl: View {
    let preview: Bool
    @ObservedObject private var controller = AppControlPreferencesController.shared

    var body: some View {
        Picker("界面语言", selection: Binding(
            get: { preview ? .system : controller.language },
            set: { controller.language = $0 }
        )) {
            ForEach(InterfaceLanguagePreference.allCases) { language in
                InterfaceText(language.title).tag(language)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .disabled(preview)
        .accessibilityIdentifier("settings.interfaceLanguage")
    }
}

struct LaunchAtLoginToggle: View {
    let preview: Bool
    @ObservedObject private var controller = AppControlPreferencesController.shared

    var body: some View {
        Toggle("登录时自动启动", isOn: Binding(
            get: { preview ? false : controller.launchAtLogin },
            set: { _ = controller.setLaunchAtLogin($0) }
        ))
        .toggleStyle(.switch)
        .labelsHidden()
        .disabled(preview)
        .accessibilityIdentifier("settings.launchAtLogin")
        .onAppear { if !preview { controller.refreshLaunchAtLogin() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !preview { controller.refreshLaunchAtLogin() }
        }
        if !preview, let issue = controller.lastError { Text(issue).font(.caption).foregroundStyle(.orange) }
    }
}

struct HideDockIconToggle: View {
    let preview: Bool
    @ObservedObject private var controller = AppControlPreferencesController.shared

    var body: some View {
        Toggle("隐藏程序坞图标", isOn: Binding(
            get: { preview ? false : controller.hideDockIcon },
            set: { _ = controller.setHideDockIcon($0) }
        ))
        .toggleStyle(.switch)
        .labelsHidden()
        .disabled(preview)
        .accessibilityIdentifier("settings.hideDockIcon")
    }
}

struct ShowsAIEntryToggle: View {
    let preview: Bool
    @ObservedObject private var controller = AppControlPreferencesController.shared

    var body: some View {
        Toggle("显示 AI 工具清理与维护入口", isOn: Binding(
            get: { preview ? true : controller.showsAIEntry },
            set: { controller.showsAIEntry = $0 }
        ))
        .toggleStyle(.switch)
        .labelsHidden()
        .disabled(preview)
        .accessibilityIdentifier("settings.showsAIEntry")
    }
}

struct FastUninstallToggle: View {
    let preview: Bool
    @ObservedObject private var controller = AppControlPreferencesController.shared

    var body: some View {
        Toggle("快速卸载模式", isOn: Binding(
            get: { preview ? false : controller.fastUninstall },
            set: { controller.fastUninstall = $0 }
        ))
        .toggleStyle(.switch)
        .labelsHidden()
        .disabled(preview)
        .accessibilityIdentifier("settings.fastUninstall")
    }
}

struct BetaUpdatesToggle: View {
    let preview: Bool
    @ObservedObject private var controller = SelfUpdateController.shared

    var body: some View {
        Toggle("接收测试版更新", isOn: Binding(
            get: { preview ? false : controller.channel == .beta },
            set: { controller.channel = $0 ? .beta : .stable }
        ))
        .toggleStyle(.switch)
        .labelsHidden()
        .disabled(preview)
        .accessibilityIdentifier("settings.betaUpdates")
    }
}
