import ResourceCore
import SwiftUI

/// F131 · Claude Code 重复对话清理界面。
/// 预览只显示合成重复候选且禁用操作；实时模式先扫描固定 `.claude/projects` 目录，
/// 保留最新副本，只把所选较旧副本确认后移到废纸篓。
struct AIClaudeDuplicateView: View {
    let preview: Bool

    var body: some View {
        if preview {
            AIClaudeDuplicateContent(
                preview: true,
                duplicates: Self.sampleDuplicates,
                selected: [],
                outcomes: [:],
                busy: false,
                notice: nil,
                incomplete: [],
                onScan: {},
                onToggle: { _ in },
                onMove: {}
            )
        } else {
            AIClaudeDuplicateLiveContent()
        }
    }

    private static let sampleDuplicates = [
        AIClaudeDuplicateAudit.Duplicate(
            id: ".claude/projects/old-folder/session-1.jsonl",
            sessionID: "session-1.jsonl",
            path: ".claude/projects/old-folder/session-1.jsonl",
            keptPath: ".claude/projects/current-folder/session-1.jsonl",
            lastModified: Date(timeIntervalSince1970: 1_700_000_000),
            logicalBytes: 64_000,
            keptLastModified: Date(timeIntervalSince1970: 1_700_500_000)
        )
    ]
}

@MainActor
private struct AIClaudeDuplicateLiveContent: View {
    @ObservedObject private var controller = AIClaudeDuplicateController.shared
    @State private var selected: Set<String> = []
    @State private var busy = false
    @State private var notice: String?
    @State private var showConfirm = false

    var body: some View {
        AIClaudeDuplicateContent(
            preview: false,
            duplicates: controller.report?.duplicates ?? [],
            selected: selected,
            outcomes: controller.outcomes,
            busy: busy,
            notice: notice,
            incomplete: controller.report?.incomplete ?? [],
            onScan: { startScan() },
            onToggle: { id in
                if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
            },
            onMove: {
                guard !selected.isEmpty else { return }
                showConfirm = true
            }
        )
        .confirmationDialog(
            "清理所选 Claude Code 重复对话副本？",
            isPresented: $showConfirm,
            titleVisibility: .visible
        ) {
            Button("移到废纸篓", role: .destructive) {
                let result = controller.execute(selectedIDs: selected, confirmed: true)
                notice = summary(result)
                let moved = result.filter { $0.value == .movedToTrash }.map(\.key)
                selected.subtract(moved)
                showConfirm = false
            }
            Button("取消", role: .cancel) { showConfirm = false }
        } message: {
            Text("只把较旧副本移到废纸篓，保留最新副本；最新副本缺失或变化时会阻止删除。可从废纸篓恢复。")
        }
    }

    private func startScan() {
        guard !busy else { return }
        busy = true
        notice = nil
        selected = []
        Task { @MainActor in
            _ = await controller.scan()
            busy = false
        }
    }

    private func summary(_ result: [String: AIClaudeDuplicateOutcome]) -> String {
        var moved = 0, blocked = 0, failed = 0
        for outcome in result.values {
            switch outcome {
            case .movedToTrash: moved += 1
            case .blocked: blocked += 1
            case .failed: failed += 1
            }
        }
        var parts: [String] = []
        if moved > 0 { parts.append("移到废纸篓 \(moved) 个") }
        if blocked > 0 { parts.append("阻止 \(blocked) 个") }
        if failed > 0 { parts.append("失败 \(failed) 个") }
        return parts.isEmpty ? "未执行任何操作。" : parts.joined(separator: " · ")
    }
}

private struct AIClaudeDuplicateContent: View {
    let preview: Bool
    let duplicates: [AIClaudeDuplicateAudit.Duplicate]
    let selected: Set<String>
    let outcomes: [String: AIClaudeDuplicateOutcome]
    let busy: Bool
    let notice: String?
    let incomplete: [String]
    let onScan: () -> Void
    let onToggle: (String) -> Void
    let onMove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Claude Code 重复对话").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                if busy && !preview { ProgressView().controlSize(.small) }
                Button("移到废纸篓所选（\(selected.count)）", action: onMove)
                    .disabled(preview || busy || selected.isEmpty)
                    .accessibilityIdentifier("ai.claudeDuplicate.move")
            }
            Text("只比较 .claude/projects 下的会话文件名与元数据：同一文件名保留最新副本，较旧副本列为重复候选；不读取对话正文。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("扫描重复对话", action: onScan)
                    .disabled(preview || busy)
                    .accessibilityIdentifier("ai.claudeDuplicate.scan")
            }
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("ai.claudeDuplicate.notice")
            }
            if duplicates.isEmpty {
                Text(preview ? "预览样例：不读取本机会话目录。" : (busy ? "正在扫描重复会话…" : "未发现同一会话文件名出现在多个项目文件夹。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(duplicates) { duplicate in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Button {
                            onToggle(duplicate.id)
                        } label: {
                            Image(systemName: selected.contains(duplicate.id) ? "checkmark.square.fill" : "square")
                        }
                        .buttonStyle(.plain)
                        .disabled(preview)
                        .accessibilityIdentifier("ai.claudeDuplicate.select.\(duplicate.id)")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(duplicate.path)
                                .font(.caption.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text("保留：\(duplicate.keptPath)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text("较旧副本：\(activity(duplicate.lastModified)) · \(size(duplicate.logicalBytes))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            if let outcome = outcomes[duplicate.id] {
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
            Text(AIClaudeDuplicateAudit.note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary))
        .accessibilityIdentifier("ai.claudeDuplicate.section")
    }

    private func activity(_ date: Date?) -> String {
        guard let date else { return "时间未知" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private func size(_ bytes: UInt64?) -> String {
        guard let bytes else { return "大小未知" }
        return DashboardFormat.bytes(bytes)
    }

    private func outcomeColor(_ outcome: AIClaudeDuplicateOutcome) -> Color {
        switch outcome {
        case .movedToTrash: return .green
        case .blocked, .failed: return .orange
        }
    }
}
