import SwiftUI

/// F058 · 菜单栏动画形象设置与开关界面。
/// 预览不创建 NSStatusItem；实时模式按需在菜单栏安装真实状态项。
struct MenuBarRunnerSettingsView: View {
    let preview: Bool

    var body: some View {
        if preview {
            MenuBarRunnerContent(
                preview: true,
                isEnabled: false,
                style: .runner,
                direction: .right,
                animationMode: .dynamic,
                effectiveStatic: false,
                lastError: nil,
                onToggle: {},
                onStyle: { _ in },
                onDirection: { _ in },
                onAnimation: { _ in }
            )
        } else {
            MenuBarRunnerLiveContent()
        }
    }
}

@MainActor
private struct MenuBarRunnerLiveContent: View {
    @ObservedObject private var controller = MenuBarRunnerController.shared

    var body: some View {
        MenuBarRunnerContent(
            preview: false,
            isEnabled: controller.isEnabled,
            style: controller.style,
            direction: controller.direction,
            animationMode: controller.animationMode,
            effectiveStatic: controller.isEffectivelyStatic,
            lastError: controller.lastError,
            onToggle: {
                if controller.isEnabled {
                    controller.disable()
                } else {
                    _ = controller.enable()
                }
            },
            onStyle: { controller.style = $0 },
            onDirection: { controller.direction = $0 },
            onAnimation: { controller.animationMode = $0 }
        )
    }
}

private struct MenuBarRunnerContent: View {
    let preview: Bool
    let isEnabled: Bool
    let style: MenuBarRunnerStyle
    let direction: MenuBarRunnerDirection
    let animationMode: MenuBarRunnerAnimation
    let effectiveStatic: Bool
    let lastError: String?
    let onToggle: () -> Void
    let onStyle: (MenuBarRunnerStyle) -> Void
    let onDirection: (MenuBarRunnerDirection) -> Void
    let onAnimation: (MenuBarRunnerAnimation) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("菜单栏动画形象").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                Text(isEnabled ? "已在菜单栏显示" : "未显示")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(isEnabled ? Color.green : Color.secondary)
                    .accessibilityIdentifier("settings.menuBarRunner.status")
                Button(isEnabled ? "移除菜单栏形象" : "在菜单栏显示形象", action: onToggle)
                    .disabled(preview)
                    .accessibilityIdentifier("settings.menuBarRunner.toggle")
            }
            Text("在系统菜单栏显示动画形象，菜单可打开主窗口、切换保持常亮、进入清洁屏幕或退出。动态帧速随 CPU 负载变化；系统减弱动态效果或闲置超过 2 分钟时保持静态。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 14) {
                pickerRow("形象") {
                    Picker("", selection: Binding(get: { style }, set: onStyle)) {
                        ForEach(MenuBarRunnerStyle.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 96)
                    .disabled(preview)
                    .accessibilityIdentifier("settings.menuBarRunner.style")
                }
                pickerRow("方向") {
                    Picker("", selection: Binding(get: { direction }, set: onDirection)) {
                        ForEach(MenuBarRunnerDirection.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 82)
                    .disabled(preview)
                    .accessibilityIdentifier("settings.menuBarRunner.direction")
                }
                pickerRow("动画") {
                    Picker("", selection: Binding(get: { animationMode }, set: onAnimation)) {
                        ForEach(MenuBarRunnerAnimation.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 82)
                    .disabled(preview)
                    .accessibilityIdentifier("settings.menuBarRunner.animation")
                }
            }
            if isEnabled && effectiveStatic {
                Text(animationMode == .static ? "当前为静态模式。" : "当前因减弱动态效果或闲置而保持静态。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("settings.menuBarRunner.staticNote")
            }
            if let lastError {
                Text(lastError)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.menuBarRunner.error")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary))
        .accessibilityIdentifier("settings.menuBarRunner.section")
    }

    private func pickerRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            content()
        }
    }
}
