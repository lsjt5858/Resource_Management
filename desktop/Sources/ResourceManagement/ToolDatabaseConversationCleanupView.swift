import SwiftUI

/// F130 · 工具数据库中的旧聊天记录清理界面。
/// 预览只显示合成候选且禁用操作；实时模式扫描 Codex 状态数据库，确认并退出 Codex 后先备份再删除旧记录。
struct ToolDatabaseConversationCleanupView: View {
    let preview: Bool

    var body: some View {
        if preview {
            ToolDatabaseConversationCleanupContent(
                preview: true,
                retentionDays: 30,
                candidates: Self.sampleCandidates,
                selected: [],
                outcomes: [:],
                isCodexRunning: false,
                incomplete: [],
                notice: nil,
                onDays: { _ in },
                onScan: {},
                onToggle: { _ in },
                onClear: {}
            )
        } else {
            ToolDatabaseConversationCleanupLiveContent()
        }
    }

    private static let sampleCandidates = [
        ToolDatabaseConversation(
            id: "example-old-thread",
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            rolloutPath: nil
        )
    ]
}

@MainActor
private struct ToolDatabaseConversationCleanupLiveContent: View {
    @ObservedObject private var controller = ToolDatabaseConversationCleanupController.shared
    @State private var retentionDays = 30
    @State private var selected: Set<String> = []
    @State private var notice: String?
    @State private var showConfirm = false

    private let options = [7, 30, 90, 180, 365]

    var body: some View {
        ToolDatabaseConversationCleanupContent(
            preview: false,
            retentionDays: retentionDays,
            candidates: controller.candidates,
            selected: selected,
            outcomes: controller.outcomes,
            isCodexRunning: controller.isCodexRunning,
            incomplete: controller.incomplete,
            notice: notice ?? controller.lastMessage,
            onDays: { retentionDays = $0 },
            onScan: {
                controller.scan(days: retentionDays)
                selected = Set(controller.candidates.map(\.id))
                notice = controller.candidates.isEmpty ? "未发现超过所选保留期的 Codex 数据库对话。" : nil
            },
            onToggle: { id in
                if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
            },
            onClear: {
                guard !selected.isEmpty else { return }
                showConfirm = true
            }
        )
        .confirmationDialog(
            "清理数据库中的旧对话？",
            isPresented: $showConfirm,
            titleVisibility: .visible
        ) {
            Button("清理并保留恢复副本", role: .destructive) {
                let result = controller.execute(selectedIDs: selected, confirmed: true)
                let cleared = result.values.filter { if case .cleared = $0 { return true }; return false }.count
                notice = cleared > 0 ? "已清理 \(cleared) 条旧对话记录，恢复副本已保存。" : "未清理任何对话。"
                selected = []
                showConfirm = false
            }
            Button("取消", role: .cancel) { showConfirm = false }
        } message: {
            Text("会从 Codex 最新 state_*.sqlite 的 threads 表删除所选旧对话记录；清理前保留数据库恢复副本；需先退出 Codex；不删除 rollout 文件或项目文件。")
        }
    }
}

private struct ToolDatabaseConversationCleanupContent: View {
    let preview: Bool
    let retentionDays: Int
    let candidates: [ToolDatabaseConversation]
    let selected: Set<String>
    let outcomes: [String: ToolDatabaseConversationOutcome]
    let isCodexRunning: Bool
    let incomplete: [String]
    let notice: String?
    let onDays: (Int) -> Void
    let onScan: () -> Void
    let onToggle: (String) -> Void
    let onClear: () -> Void

    private let options = [7, 30, 90, 180, 365]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("工具数据库中的聊天记录").font(.headline)
                if preview { SampleBadge() }
                if isCodexRunning {
                    Text("Codex 正在运行")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
                Spacer(minLength: 12)
                Button("清理并保留恢复副本（\(selected.count)）", action: onClear)
                    .disabled(preview || isCodexRunning || selected.isEmpty)
                    .accessibilityIdentifier("ai.databaseConversations.clear")
            }
            Text("只扫描 Codex 最新 state_*.sqlite 的 threads 表，按保留期列出旧对话；确认且 Codex 未运行后先创建恢复副本再删除数据库记录；不删除 rollout 文件或项目文件。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Picker("保留期", selection: Binding(get: { retentionDays }, set: onDays)) {
                    ForEach(options, id: \.self) { days in
                        Text("\(days) 天").tag(days)
                    }
                }
                .pickerStyle(.menu)
                .fixedSize()
                .disabled(preview)
                .accessibilityIdentifier("ai.databaseConversations.days")
                Button("扫描旧对话", action: onScan)
                    .disabled(preview)
                    .accessibilityIdentifier("ai.databaseConversations.scan")
            }
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("ai.databaseConversations.notice")
            }
            if candidates.isEmpty {
                Text(preview ? "预览样例：不读取本机工具数据库。" : "尚未发现超过所选保留期的旧对话记录。点击「扫描旧对话」检查。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(candidates) { candidate in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Button {
                            onToggle(candidate.id)
                        } label: {
                            Image(systemName: selected.contains(candidate.id) ? "checkmark.square.fill" : "square")
                        }
                        .buttonStyle(.plain)
                        .disabled(preview)
                        .accessibilityIdentifier("ai.databaseConversations.select.\(candidate.id)")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(candidate.id)
                                .font(.caption.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text("最近更新：\(dateText(candidate.updatedAt))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            if let outcome = outcomes[candidate.id] {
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
        .accessibilityIdentifier("ai.databaseConversations.section")
    }

    private func dateText(_ date: Date?) -> String {
        guard let date else { return "时间未知" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private func outcomeColor(_ outcome: ToolDatabaseConversationOutcome) -> Color {
        switch outcome {
        case .cleared: return .green
        case .blocked, .failed: return .orange
        }
    }
}
