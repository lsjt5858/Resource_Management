import SwiftUI

/// F065 · 外屏硬件亮度与音量媒体键控制界面。
struct ExternalDisplayControlToolView: View {
    let preview: Bool

    var body: some View {
        if preview {
            ExternalDisplayControlContent(
                preview: true,
                isEnabled: false,
                pointerDisplayName: "外接显示器 1",
                notice: nil,
                lastError: nil,
                onToggle: {}
            )
        } else {
            ExternalDisplayControlLiveContent()
        }
    }
}

@MainActor
private struct ExternalDisplayControlLiveContent: View {
    @ObservedObject private var controller = ExternalDisplayControlController.shared

    var body: some View {
        ExternalDisplayControlContent(
            preview: false,
            isEnabled: controller.isEnabled,
            pointerDisplayName: controller.pointerDisplay?.name,
            notice: controller.notice,
            lastError: controller.lastError,
            onToggle: {
                if controller.isEnabled {
                    controller.disable()
                } else {
                    _ = controller.enable()
                }
            }
        )
        .onAppear { controller.refreshPointerDisplay() }
    }
}

private struct ExternalDisplayControlContent: View {
    let preview: Bool
    let isEnabled: Bool
    let pointerDisplayName: String?
    let notice: String?
    let lastError: String?
    let onToggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("外屏亮度与音量媒体键").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                Button(isEnabled ? "关闭媒体键控制" : "启用媒体键控制", action: onToggle)
                    .controlSize(.small)
                    .disabled(preview)
                    .accessibilityIdentifier("systemTools.externalDisplayControl.toggle")
            }
            Text(isEnabled ? "已启用（默认关闭；按指针所在屏幕调节亮度，HDMI/DisplayPort 输出可调音量与静音）" : "默认关闭；需要辅助功能权限、兼容显示器与 HDMI/DisplayPort 音频输出；通过固定硬件助手控制。")
                .font(.callout.weight(.medium))
                .foregroundStyle(isEnabled ? Color.primary : Color.secondary)
                .accessibilityIdentifier("systemTools.externalDisplayControl.status")
            if let pointerDisplayName {
                Text("指针所在屏幕：\(pointerDisplayName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("媒体键仅在已启用且指针位于兼容屏幕时消费；亮度或音量不可用时不消费按键并提示；不修改显示器排列或系统音量默认设备。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let notice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let lastError {
                Text(lastError)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary))
        .accessibilityIdentifier("systemTools.externalDisplayControl.section")
    }
}
