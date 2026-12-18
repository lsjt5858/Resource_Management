import ResourceCore
import SwiftUI

/// F062 · 隐藏桌面图标和小组件真实工具界面。
/// 预览不创建控制器或执行命令；实时操作会写偏好并在隐藏/恢复时重启访达，需确认。
struct DesktopVisibilityToolView: View {
    let preview: Bool

    var body: some View {
        if preview {
            DesktopVisibilityPreviewContent()
        } else {
            DesktopVisibilityLiveContent()
        }
    }
}

private struct DesktopVisibilityPreviewContent: View {
    var body: some View {
        DesktopVisibilityContent(
            preview: true,
            isHidden: false,
            lastError: nil,
            onRequestAction: {}
        )
    }
}

private struct DesktopVisibilityLiveContent: View {
    @ObservedObject private var controller = DesktopVisibilityController.shared
    @State private var pendingAction: PendingAction?

    private enum PendingAction: Identifiable {
        case hide
        case restore

        var id: String {
            switch self {
            case .hide: return "hide"
            case .restore: return "restore"
            }
        }

        var title: String {
            switch self {
            case .hide: return "隐藏桌面图标和小组件？"
            case .restore: return "恢复桌面显示？"
            }
        }

        var buttonTitle: String {
            switch self {
            case .hide: return "隐藏并重启访达"
            case .restore: return "恢复并重启访达"
            }
        }

        var message: String {
            switch self {
            case .hide:
                return "不会删除桌面文件；访达会短暂重启，恢复时回到隐藏前的小组件设置。"
            case .restore:
                return "将写回隐藏前记录的桌面图标与小组件设置，访达会短暂重启。"
            }
        }
    }

    var body: some View {
        DesktopVisibilityContent(
            preview: false,
            isHidden: controller.isHidden,
            lastError: controller.lastError,
            onRequestAction: {
                pendingAction = controller.isHidden ? .restore : .hide
            }
        )
        .confirmationDialog(
            pendingAction?.title ?? "",
            isPresented: Binding(
                get: { pendingAction != nil },
                set: { if !$0 { pendingAction = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let pendingAction {
                Button(pendingAction.buttonTitle, role: pendingAction.id == "hide" ? .destructive : nil) {
                    switch pendingAction {
                    case .hide: _ = controller.hide()
                    case .restore: _ = controller.restore()
                    }
                    self.pendingAction = nil
                }
                Button("取消", role: .cancel) {
                    self.pendingAction = nil
                }
            }
        } message: {
            if let pendingAction {
                Text(pendingAction.message)
            }
        }
    }
}

private struct DesktopVisibilityContent: View {
    let preview: Bool
    let isHidden: Bool
    let lastError: String?
    let onRequestAction: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("桌面显示").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                Text(isHidden ? "桌面已隐藏" : "桌面正常显示")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(isHidden ? Color.orange : Color.secondary)
                    .accessibilityIdentifier("tools.desktopVisibility.status")
            }
            Text("临时隐藏桌面图标和小组件，不删除文件；恢复时写回隐藏前记录的小组件设置。应用时访达会短暂重启。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Button(isHidden ? "恢复桌面显示" : "隐藏桌面图标与小组件", action: onRequestAction)
                    .disabled(preview)
                    .accessibilityIdentifier("tools.desktopVisibility.toggle")
                Spacer(minLength: 8)
            }

            if let lastError {
                Text(lastError)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("tools.desktopVisibility.error")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary))
        .accessibilityIdentifier("tools.desktopVisibility.section")
    }
}
