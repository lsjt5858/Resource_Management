import SwiftUI

/// F153 · 修复磁盘读写权限界面。
/// 预览只显示合成状态且禁用操作；实时模式先检查主目录权限，确认后调用系统修复命令。
struct DiskPermissionRepairView: View {
    let preview: Bool

    var body: some View {
        if preview {
            DiskPermissionRepairContent(
                preview: true,
                status: .needsRepair,
                message: nil,
                onCheck: {},
                onRepair: {}
            )
        } else {
            DiskPermissionRepairLiveContent()
        }
    }
}

@MainActor
private struct DiskPermissionRepairLiveContent: View {
    @ObservedObject private var controller = DiskPermissionRepairController.shared
    @State private var showConfirm = false

    var body: some View {
        DiskPermissionRepairContent(
            preview: false,
            status: controller.status,
            message: controller.lastMessage,
            onCheck: { controller.refresh() },
            onRepair: { showConfirm = true }
        )
        .confirmationDialog(
            "修复磁盘读写权限？",
            isPresented: $showConfirm,
            titleVisibility: .visible
        ) {
            Button("修复权限（需要管理员授权）", role: .destructive) {
                _ = controller.repair(confirmed: true)
                showConfirm = false
            }
            Button("取消", role: .cancel) { showConfirm = false }
        } message: {
            Text("将调用系统 diskutil resetUserPermissions 重置当前用户主目录权限，需要管理员授权；不会删除文件，也不会修改其他用户或其他磁盘。")
        }
    }
}

private struct DiskPermissionRepairContent: View {
    let preview: Bool
    let status: DiskPermissionStatus?
    let message: String?
    let onCheck: () -> Void
    let onRepair: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("修复磁盘读写权限").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                Button("检查主目录权限", action: onCheck)
                    .controlSize(.small)
                    .disabled(preview)
                    .accessibilityIdentifier("maintenance.diskPermissions.check")
                Button("修复权限…", action: onRepair)
                    .controlSize(.small)
                    .disabled(preview || status != .needsRepair)
                    .accessibilityIdentifier("maintenance.diskPermissions.repair")
            }
            Text(status?.label ?? "尚未检查。点击「检查主目录权限」查看当前用户主目录所有者与读写权限。")
                .font(.callout.weight(.medium))
                .foregroundStyle(status == .needsRepair ? Color.orange : Color.secondary)
                .accessibilityIdentifier("maintenance.diskPermissions.status")
            Text("只检查当前用户主目录权限；权限正常时跳过；需要修复时经确认请求管理员授权调用固定 /usr/sbin/diskutil resetUserPermissions / <uid>，不删除文件、不修改其他用户或其他磁盘。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(message.contains("失败") || message.contains("阻止") ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("maintenance.diskPermissions.message")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary))
        .accessibilityIdentifier("maintenance.diskPermissions.section")
    }
}
