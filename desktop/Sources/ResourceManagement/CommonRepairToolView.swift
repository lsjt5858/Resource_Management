import SwiftUI

/// F043 · 常见故障定向修复真实界面。
/// 预览只显示合成结果，不执行任何命令；实时模式执行用户级进程刷新与剪贴板清空。
struct CommonRepairToolView: View {
    let preview: Bool

    var body: some View {
        if preview {
            CommonRepairContent(
                preview: true,
                outcomes: Self.sampleOutcomes,
                recording: nil,
                onRun: { _ in }
            )
        } else {
            CommonRepairLiveContent()
        }
    }

    private static let sampleOutcomes: [CommonRepairController.RepairAction: CommonRepairController.Outcome] = [
        .inputMethod: .completed,
        .notificationCenter: .completed,
        .spotlight: .skipped("相关进程未运行，无需刷新")
    ]
}

private struct CommonRepairLiveContent: View {
    @ObservedObject private var controller = CommonRepairController.shared
    @State private var confirmingClipboard = false
    @State private var runningAction: CommonRepairController.RepairAction?

    var body: some View {
        CommonRepairContent(
            preview: false,
            outcomes: controller.outcomes,
            recording: runningAction,
            onRun: { action in
                if action == .clipboard {
                    confirmingClipboard = true
                } else {
                    runningAction = action
                    _ = controller.run(action)
                    runningAction = nil
                }
            }
        )
        .confirmationDialog(
            "清空系统剪贴板？",
            isPresented: $confirmingClipboard,
            titleVisibility: .visible
        ) {
            Button("清空剪贴板", role: .destructive) {
                runningAction = .clipboard
                _ = controller.run(.clipboard)
                runningAction = nil
                confirmingClipboard = false
            }
            Button("取消", role: .cancel) {
                confirmingClipboard = false
            }
        } message: {
            Text("当前剪贴板内容会被清空且无法恢复；不会删除文稿或文件。")
        }
    }
}

private struct CommonRepairContent: View {
    let preview: Bool
    let outcomes: [CommonRepairController.RepairAction: CommonRepairController.Outcome]
    let recording: CommonRepairController.RepairAction?
    let onRun: (CommonRepairController.RepairAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("常见故障修复").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                Text("仅刷新界面服务，不删除文稿")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("按需重启输入法切换、通知中心或 Spotlight 界面进程，或清空系统剪贴板；不重建索引、不清除个人文档，也不申请管理员权限。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(CommonRepairController.RepairAction.allCases) { action in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(action.title).font(.body.weight(.medium))
                        Text(action.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 10)
                    if let outcome = outcomes[action] {
                        Text(outcome.title)
                            .font(.caption)
                            .foregroundStyle(outcomeColor(outcome))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("tools.repair.status.\(action.rawValue)")
                    }
                    Button(recording == action ? "执行中…" : "执行") {
                        onRun(action)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(preview || recording != nil)
                    .accessibilityIdentifier("tools.repair.run.\(action.rawValue)")
                }
                .padding(.vertical, 4)
                if action != CommonRepairController.RepairAction.allCases.last {
                    Divider().opacity(0.35)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary))
        .accessibilityIdentifier("tools.repair.section")
    }

    private func outcomeColor(_ outcome: CommonRepairController.Outcome) -> Color {
        switch outcome {
        case .completed: return .green
        case .skipped: return .secondary
        case .failed: return .orange
        }
    }
}
