import ResourceCore
import SwiftUI

/// F063 · 访达剪切移动设置与状态界面。
/// 默认关闭；实时模式真实检查辅助功能权限并安装事件监听，预览不安装监听也不触发权限提示。
struct FinderCutMoveSettingsView: View {
    let preview: Bool

    var body: some View {
        if preview {
            FinderCutMoveContent(
                preview: true,
                isEnabled: false,
                cutCount: 0,
                notice: "开启后仅在访达中拦截 ⌘X / ⌘V，不覆盖同名文件。",
                lastError: nil,
                onToggle: {}
            )
        } else {
            FinderCutMoveLiveContent()
        }
    }
}

@MainActor
private struct FinderCutMoveLiveContent: View {
    @ObservedObject private var controller = FinderCutMoveController.shared

    var body: some View {
        FinderCutMoveContent(
            preview: false,
            isEnabled: controller.isEnabled,
            cutCount: controller.cutPaths.count,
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
    }
}

private struct FinderCutMoveContent: View {
    let preview: Bool
    let isEnabled: Bool
    let cutCount: Int
    let notice: String?
    let lastError: String?
    let onToggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("访达剪切移动").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                Text(isEnabled ? "已开启" : "未开启")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(isEnabled ? Color.green : Color.secondary)
                    .accessibilityIdentifier("settings.finderCut.status")
                Button(isEnabled ? "关闭访达剪切" : "开启访达剪切", action: onToggle)
                    .disabled(preview)
                    .accessibilityIdentifier("settings.finderCut.toggle")
            }
            Text("默认关闭；开启后仅在访达中用 ⌘X 标记所选文件、⌘V 移动到当前文件夹，不覆盖同名文件。依赖辅助功能权限，开启时会请求授权；不修改访达自身偏好。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if isEnabled && cutCount > 0 {
                Text("已标记剪切 \(cutCount) 项，等待在访达按 ⌘V 移动。")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("settings.finderCut.cutCount")
            }
            if let lastError {
                Text(lastError)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.finderCut.error")
            } else if let notice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.finderCut.notice")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary))
        .accessibilityIdentifier("settings.finderCut.section")
    }
}
