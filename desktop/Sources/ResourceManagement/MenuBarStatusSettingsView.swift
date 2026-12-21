import SwiftUI

/// F181 · 设置 › 菜单栏中的系统菜单栏驻留与交互控制。
struct MenuBarStatusSettingsView: View {
    let preview: Bool
    @ObservedObject private var controller = MenuBarStatusController.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("系统菜单栏驻留").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                if preview { SampleBadge() }
                Spacer()
            }
            Toggle("在菜单栏显示本工具", isOn: Binding(
                get: { preview ? false : controller.isEnabled },
                set: { enabled in
                    if enabled { _ = controller.enable() } else { controller.disable() }
                }
            ))
            .disabled(preview)
            .accessibilityIdentifier("menuBarStatus.enabled")

            Picker("菜单栏显示内容", selection: $controller.displayContent) {
                ForEach(MenuBarStatusContent.allCases) { content in
                    Text(content.title).tag(content)
                }
            }
            .pickerStyle(.menu)
            .disabled(preview || !controller.isEnabled)
            .accessibilityIdentifier("menuBarStatus.content")

            Toggle("交换左右键操作（默认左键状态面板、右键快捷菜单）", isOn: $controller.swapClickActions)
                .disabled(preview || !controller.isEnabled)
                .accessibilityIdentifier("menuBarStatus.swapClicks")

            if !preview, let error = controller.lastError {
                Text(error).font(.caption).foregroundStyle(.orange)
            }
            Text("开启后创建真实系统菜单栏状态项；菜单可打开主窗口、状态面板、保持常亮、清洁屏幕与退出。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary))
        .accessibilityIdentifier("menuBarStatus.section")
    }
}
