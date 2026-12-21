import SwiftUI

/// F073 · 硬件助手安装与移除界面。
struct HardwareHelperInstallView: View {
    let preview: Bool

    var body: some View {
        if preview {
            HardwareHelperInstallContent(
                preview: true,
                isInstalled: false,
                targetPath: "/usr/local/libexec/mole-hardware-helper",
                message: nil,
                onRefresh: {},
                onInstall: {},
                onRemove: {}
            )
        } else {
            HardwareHelperInstallLiveContent()
        }
    }
}

@MainActor
private struct HardwareHelperInstallLiveContent: View {
    @ObservedObject private var controller = HardwareHelperInstallerController.shared
    @State private var pendingAction: Action?

    private enum Action {
        case install
        case remove
    }

    var body: some View {
        HardwareHelperInstallContent(
            preview: false,
            isInstalled: controller.isInstalled,
            targetPath: controller.targetPath,
            message: controller.lastMessage,
            onRefresh: { controller.refresh() },
            onInstall: { pendingAction = .install },
            onRemove: { pendingAction = .remove }
        )
        .confirmationDialog(
            pendingAction == .remove ? "移除硬件助手？" : "安装硬件助手？",
            isPresented: Binding(
                get: { pendingAction != nil },
                set: { if !$0 { pendingAction = nil } }
            ),
            titleVisibility: .visible
        ) {
            if pendingAction == .remove {
                Button("移除助手（需要管理员授权）", role: .destructive) {
                    _ = controller.remove(confirmed: true)
                    pendingAction = nil
                }
            } else {
                Button("安装/重装助手（需要管理员授权）", role: .destructive) {
                    _ = controller.install(confirmed: true)
                    pendingAction = nil
                }
            }
            Button("取消", role: .cancel) { pendingAction = nil }
        } message: {
            Text(pendingAction == .remove
                 ? "会先恢复自动散热与正常充电，再移除固定位置的硬件助手；需要管理员授权，不删除其他文件。"
                 : "会把固定安装源安装/重装到 /usr/local/libexec/mole-hardware-helper；需要管理员授权，重装前会先恢复自动散热与正常充电。")
        }
    }
}

private struct HardwareHelperInstallContent: View {
    let preview: Bool
    let isInstalled: Bool
    let targetPath: String
    let message: String?
    let onRefresh: () -> Void
    let onInstall: () -> Void
    let onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("硬件助手安装与移除").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                Button("刷新状态", action: onRefresh)
                    .controlSize(.small)
                    .disabled(preview)
                    .accessibilityIdentifier("systemTools.helperInstall.refresh")
                Button(isInstalled ? "重装助手…" : "安装助手…", action: onInstall)
                    .controlSize(.small)
                    .disabled(preview)
                    .accessibilityIdentifier("systemTools.helperInstall.install")
                Button("移除助手…", action: onRemove)
                    .controlSize(.small)
                    .disabled(preview || !isInstalled)
                    .accessibilityIdentifier("systemTools.helperInstall.remove")
            }
            Text(isInstalled ? "当前状态：已安装" : "当前状态：未安装")
                .font(.callout.weight(.medium))
                .foregroundStyle(isInstalled ? Color.primary : Color.secondary)
                .accessibilityIdentifier("systemTools.helperInstall.status")
            Text("目标路径：\(targetPath)")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Text("对风扇和充电控制助手进行安装、重装与移除；需要管理员确认；重装或移除前会先恢复自动散热与正常充电；安装源缺失或授权取消会明确提示，不自动下载助手。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(message.contains("失败") || message.contains("阻止") ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary))
        .accessibilityIdentifier("systemTools.helperInstall.section")
    }
}
