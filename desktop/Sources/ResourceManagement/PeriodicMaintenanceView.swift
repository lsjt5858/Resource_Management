import SwiftUI

/// F155 · 执行系统例行维护界面。
/// 预览只显示合成状态且禁用操作；实时模式确认后调用固定 /usr/sbin/periodic，缺失时明确跳过。
struct PeriodicMaintenanceView: View {
    let preview: Bool

    var body: some View {
        if preview {
            PeriodicMaintenanceContent(
                preview: true,
                isAvailable: true,
                scopes: Set(PeriodicMaintenanceScope.allCases),
                message: nil,
                onCheck: {},
                onToggle: { _ in },
                onRun: {}
            )
        } else {
            PeriodicMaintenanceLiveContent()
        }
    }
}

@MainActor
private struct PeriodicMaintenanceLiveContent: View {
    @ObservedObject private var controller = PeriodicMaintenanceController.shared
    @State private var scopes: Set<PeriodicMaintenanceScope> = Set(PeriodicMaintenanceScope.allCases)
    @State private var showConfirm = false

    var body: some View {
        PeriodicMaintenanceContent(
            preview: false,
            isAvailable: controller.isAvailable,
            scopes: scopes,
            message: controller.lastMessage,
            onCheck: { controller.refresh() },
            onToggle: { scope in
                if scopes.contains(scope) { scopes.remove(scope) } else { scopes.insert(scope) }
            },
            onRun: { showConfirm = true }
        )
        .confirmationDialog(
            "执行系统例行维护？",
            isPresented: $showConfirm,
            titleVisibility: .visible
        ) {
            Button("执行（需要管理员授权）", role: .destructive) {
                let ordered = PeriodicMaintenanceScope.allCases.filter { scopes.contains($0) }
                _ = controller.run(scopes: ordered, confirmed: true)
                showConfirm = false
            }
            Button("取消", role: .cancel) { showConfirm = false }
        } message: {
            Text("将调用固定 /usr/sbin/periodic 执行所选每日/每周/每月维护，需要管理员授权；当前 macOS 已移除 periodic 时会跳过；不修改其他设置。")
        }
    }
}

private struct PeriodicMaintenanceContent: View {
    let preview: Bool
    let isAvailable: Bool
    let scopes: Set<PeriodicMaintenanceScope>
    let message: String?
    let onCheck: () -> Void
    let onToggle: (PeriodicMaintenanceScope) -> Void
    let onRun: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("执行系统例行维护").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                Button("检查命令可用性", action: onCheck)
                    .controlSize(.small)
                    .disabled(preview)
                    .accessibilityIdentifier("maintenance.periodic.check")
                Button("执行系统例行维护…", action: onRun)
                    .controlSize(.small)
                    .disabled(preview)
                    .accessibilityIdentifier("maintenance.periodic.run")
            }
            Text(isAvailable ? "当前系统提供 /usr/sbin/periodic，可执行所选维护范围。" : "尚未检查或当前 macOS 未提供 /usr/sbin/periodic；缺失时会明确跳过。")
                .font(.callout.weight(.medium))
                .foregroundStyle(isAvailable ? Color.primary : Color.secondary)
                .accessibilityIdentifier("maintenance.periodic.status")
            HStack(spacing: 12) {
                ForEach(PeriodicMaintenanceScope.allCases, id: \.rawValue) { scope in
                    Button {
                        onToggle(scope)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: scopes.contains(scope) ? "checkmark.square.fill" : "square")
                            Text(scope.label)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(preview)
                    .accessibilityIdentifier("maintenance.periodic.scope.\(scope.rawValue)")
                }
            }
            Text("使用固定 /usr/sbin/periodic 执行每日/每周/每月系统例行维护，需要管理员授权；macOS 15 已移除 periodic 时明确跳过，不伪造成功，也不修改其他系统设置。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(message.contains("失败") || message.contains("阻止") ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("maintenance.periodic.message")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary))
        .accessibilityIdentifier("maintenance.periodic.section")
    }
}
