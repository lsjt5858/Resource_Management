import SwiftUI

/// F129 · Cursor 聊天记录清理与退出登录界面。
/// 预览只显示合成数据库且禁用操作；实时模式先检查 Cursor 是否运行，确认后把固定聊天数据库移到废纸篓。
struct CursorChatCleanupView: View {
    let preview: Bool

    var body: some View {
        if preview {
            CursorChatCleanupContent(
                preview: true,
                targets: Self.sampleTargets,
                selected: [],
                outcomes: [:],
                isCursorRunning: false,
                incomplete: [],
                notice: nil,
                onScan: {},
                onToggle: { _ in },
                onSelectAll: {},
                onClear: {}
            )
        } else {
            CursorChatCleanupLiveContent()
        }
    }

    private static let sampleTargets = [
        CursorChatTarget(
            id: "Library/Application Support/Cursor/User/globalStorage/state.vscdb",
            label: "Cursor 全局聊天与登录状态数据库",
            relativePath: "Library/Application Support/Cursor/User/globalStorage/state.vscdb",
            kind: .globalState,
            fileBytes: 86_000_000,
            lastModified: Date(timeIntervalSince1970: 1_760_000_000)
        ),
        CursorChatTarget(
            id: "Library/Application Support/Cursor/User/workspaceStorage/example/state.vscdb",
            label: "Cursor 工作区聊天数据库（example）",
            relativePath: "Library/Application Support/Cursor/User/workspaceStorage/example/state.vscdb",
            kind: .workspaceState,
            fileBytes: 12_000_000,
            lastModified: Date(timeIntervalSince1970: 1_760_100_000)
        )
    ]
}

@MainActor
private struct CursorChatCleanupLiveContent: View {
    @ObservedObject private var controller = CursorChatCleanupController.shared
    @State private var selected: Set<String> = []
    @State private var notice: String?
    @State private var showConfirm = false

    var body: some View {
        CursorChatCleanupContent(
            preview: false,
            targets: controller.targets,
            selected: selected,
            outcomes: controller.outcomes,
            isCursorRunning: controller.isCursorRunning,
            incomplete: controller.incomplete,
            notice: notice ?? controller.lastMessage,
            onScan: {
                controller.refresh()
                selected = Set(controller.targets.map(\.id))
                notice = controller.targets.isEmpty ? "未发现 Cursor 聊天数据库。" : nil
            },
            onToggle: { id in
                if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
            },
            onSelectAll: {
                selected = Set(controller.targets.map(\.id))
            },
            onClear: {
                guard !selected.isEmpty else { return }
                showConfirm = true
            }
        )
        .confirmationDialog(
            "清理 Cursor 聊天记录并退出登录？",
            isPresented: $showConfirm,
            titleVisibility: .visible
        ) {
            Button("移到废纸篓", role: .destructive) {
                let result = controller.execute(selectedIDs: selected, confirmed: true)
                let cleared = result.filter { $0.value == .cleared }.count
                notice = "已清理 \(cleared) 个数据库文件；下次打开 Cursor 会重建数据库并需要重新登录。"
                selected = []
                showConfirm = false
            }
            Button("取消", role: .cancel) { showConfirm = false }
        } message: {
            Text("会把所选 Cursor 聊天数据库移到废纸篓，下次打开 Cursor 会重建数据库并退出登录；工作区打开的标签页等状态也会重置；不删除项目文件。请先退出 Cursor。")
        }
    }
}

private struct CursorChatCleanupContent: View {
    let preview: Bool
    let targets: [CursorChatTarget]
    let selected: Set<String>
    let outcomes: [String: CursorChatCleanupOutcome]
    let isCursorRunning: Bool
    let incomplete: [String]
    let notice: String?
    let onScan: () -> Void
    let onToggle: (String) -> Void
    let onSelectAll: () -> Void
    let onClear: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Cursor 聊天记录").font(.headline)
                if preview { SampleBadge() }
                if isCursorRunning {
                    Text("Cursor 正在运行")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
                Spacer(minLength: 12)
                Button("全选") { onSelectAll() }
                    .controlSize(.small)
                    .disabled(preview || targets.isEmpty)
                    .accessibilityIdentifier("ai.cursorChats.selectAll")
                Button("清理并退出登录（\(selected.count)）", action: onClear)
                    .disabled(preview || isCursorRunning || selected.isEmpty)
                    .accessibilityIdentifier("ai.cursorChats.clear")
            }
            Text("固定清理 Cursor 全局聊天/登录状态数据库、工作区聊天数据库与对话搜索索引；移到废纸篓后可从废纸篓恢复，下次打开 Cursor 会重建并需要重新登录；不删除项目文件。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("检查 Cursor 聊天数据", action: onScan)
                    .disabled(preview)
                    .accessibilityIdentifier("ai.cursorChats.scan")
            }
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("ai.cursorChats.notice")
            }
            if targets.isEmpty {
                Text(preview ? "预览样例：不读取本机 Cursor 数据目录。" : "尚未检查。点击「检查 Cursor 聊天数据」查看固定路径中的数据库文件。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(targets) { target in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Button {
                            onToggle(target.id)
                        } label: {
                            Image(systemName: selected.contains(target.id) ? "checkmark.square.fill" : "square")
                        }
                        .buttonStyle(.plain)
                        .disabled(preview)
                        .accessibilityIdentifier("ai.cursorChats.select.\(target.id)")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(target.label).font(.callout.weight(.medium))
                            Text("~/" + target.relativePath)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text("\(DashboardFormat.bytes(target.fileBytes)) · 最近修改：\(dateText(target.lastModified))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            if let outcome = outcomes[target.id] {
                                Text(outcome.title)
                                    .font(.caption2)
                                    .foregroundStyle(outcomeColor(outcome))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.background.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
                }
            }
            if !incomplete.isEmpty {
                Text("读取不完整：" + incomplete.joined(separator: "；"))
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary))
        .accessibilityIdentifier("ai.cursorChats.section")
    }

    private func dateText(_ date: Date?) -> String {
        guard let date else { return "时间未知" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private func outcomeColor(_ outcome: CursorChatCleanupOutcome) -> Color {
        switch outcome {
        case .cleared: return .green
        case .blocked, .failed: return .orange
        }
    }
}
