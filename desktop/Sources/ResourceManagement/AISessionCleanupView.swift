import ResourceCore
import SwiftUI

/// F124 / F126 / F159 · 文件型 AI 会话清理界面。
/// 预览只显示合成样例且禁用操作；实时模式先扫描固定文件型会话目录，按工具选择后确认移到废纸篓。
struct AISessionCleanupView: View {
    let preview: Bool

    var body: some View {
        if preview {
            AISessionCleanupContent(
                preview: true,
                retentionDays: .constant(30),
                candidates: Self.sampleCandidates,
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
            AISessionCleanupLiveContent()
        }
    }

    private static let sampleCandidates = [
        AIFileSessionCleanupAudit.Session(
            id: ".claude/projects/example/old-claude.jsonl",
            tool: "Claude Code",
            source: ".claude/projects",
            lastModified: Date(timeIntervalSince1970: 1_700_000_000),
            logicalBytes: 128_000
        ),
        AIFileSessionCleanupAudit.Session(
            id: ".codex/sessions/2025/01/old-codex.jsonl",
            tool: "Codex",
            source: ".codex/sessions",
            lastModified: Date(timeIntervalSince1970: 1_700_100_000),
            logicalBytes: 48_000
        ),
        AIFileSessionCleanupAudit.Session(
            id: ".pi/agent/sessions/--example--/old-pi.jsonl",
            tool: "Pi",
            source: ".pi/agent/sessions",
            lastModified: Date(timeIntervalSince1970: 1_700_200_000),
            logicalBytes: 32_000
        ),
        AIFileSessionCleanupAudit.Session(
            id: ".cursor/projects/example/agent-transcripts/chat-1/chat-1.jsonl",
            tool: "Cursor 文本副本",
            source: ".cursor/projects",
            lastModified: Date(timeIntervalSince1970: 1_700_300_000),
            logicalBytes: 24_000
        )
    ]
}

@MainActor
private struct AISessionCleanupLiveContent: View {
    @ObservedObject private var controller = AISessionCleanupController.shared
    @State private var retentionDays = 30
    @State private var selected: Set<String> = []
    @State private var busy = false
    @State private var notice: String?
    @State private var showConfirm = false

    private let options = [7, 30, 90, 180, 365]

    var body: some View {
        AISessionCleanupContent(
            preview: false,
            retentionDays: $retentionDays,
            candidates: controller.report?.candidates ?? [],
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
            "清理所选文件型会话？",
            isPresented: $showConfirm,
            titleVisibility: .visible
        ) {
            Button("移到废纸篓", role: .destructive) {
                let result = controller.execute(
                    tool: nil,
                    days: retentionDays,
                    selectedIDs: selected,
                    confirmed: true
                )
                notice = summary(result)
                let moved = result.filter { $0.value == .movedToTrash }.map(\.key)
                selected.subtract(moved)
                showConfirm = false
            }
            Button("取消", role: .cancel) { showConfirm = false }
        } message: {
            Text("将把所选文件移到废纸篓，可从废纸篓恢复；清理后对应对话可能无法在原工具中继续（尤其 Codex）。Cursor 仅处理对话文本副本，不清空聊天数据库或退出登录。")
        }
    }

    private func startScan() {
        guard !busy else { return }
        busy = true
        notice = nil
        selected = []
        Task { @MainActor in
            _ = await controller.scan(days: retentionDays)
            busy = false
        }
    }

    private func summary(_ result: [String: AISessionCleanupOutcome]) -> String {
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

private struct AISessionCleanupContent: View {
    let preview: Bool
    @Binding var retentionDays: Int
    let candidates: [AIFileSessionCleanupAudit.Session]
    let selected: Set<String>
    let outcomes: [String: AISessionCleanupOutcome]
    let busy: Bool
    let notice: String?
    let incomplete: [String]
    let onScan: () -> Void
    let onToggle: (String) -> Void
    let onMove: () -> Void

    private let options = [7, 30, 90, 180, 365]

    private var sections: [(tool: String, rows: [AIFileSessionCleanupAudit.Session])] {
        AIFileSessionCleanupAudit.tools.compactMap { tool in
            let rows = candidates.filter { $0.tool == tool }
            return rows.isEmpty ? nil : (tool, rows)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("文件型 AI 会话清理").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                if busy && !preview { ProgressView().controlSize(.small) }
                Button("移到废纸篓所选（\(selected.count)）", action: onMove)
                    .disabled(preview || busy || selected.isEmpty)
                    .accessibilityIdentifier("ai.sessionCleanup.move")
            }
            Text("按保留期扫描并清理文件型历史（Claude Code、Codex、Pi）与 Cursor 对话文本副本；不读取对话正文，不处理 Cursor 聊天数据库或登录状态。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Picker("保留期", selection: $retentionDays) {
                    ForEach(options, id: \.self) { days in
                        Text("\(days) 天").tag(days)
                    }
                }
                .pickerStyle(.menu)
                .fixedSize()
                .disabled(preview || busy)
                .accessibilityIdentifier("ai.sessionCleanup.days")
                Button("扫描可清理会话", action: onScan)
                    .disabled(preview || busy)
                    .accessibilityIdentifier("ai.sessionCleanup.scan")
            }
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("ai.sessionCleanup.notice")
            }
            if candidates.isEmpty {
                Text(preview ? "预览样例：不读取本机会话目录。" : (busy ? "正在扫描会话元数据…" : "尚未发现超过所选保留期的文件型会话。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(sections, id: \.tool) { section in
                    toolSection(section.tool, rows: section.rows)
                }
            }
            if !incomplete.isEmpty {
                Text("读取不完整：" + incomplete.joined(separator: "；"))
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(AIFileSessionCleanupAudit.note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary))
        .accessibilityIdentifier("ai.sessionCleanup.section")
    }

    private func toolSection(_ tool: String, rows: [AIFileSessionCleanupAudit.Session]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(tool).font(.callout.weight(.semibold))
                Spacer(minLength: 8)
                Text("\(rows.count) 个超过 \(retentionDays) 天未更新")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            ForEach(rows) { record in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Button {
                        onToggle(record.id)
                    } label: {
                        Image(systemName: selected.contains(record.id) ? "checkmark.square.fill" : "square")
                    }
                    .buttonStyle(.plain)
                    .disabled(preview)
                    .accessibilityIdentifier("ai.sessionCleanup.select.\(record.id)")
                    VStack(alignment: .leading, spacing: 1) {
                        Text(record.id)
                            .font(.caption.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("最近活动：\(activity(record.lastModified)) · \(size(record.logicalBytes))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if let outcome = outcomes[record.id] {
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
    }

    private func activity(_ date: Date?) -> String {
        guard let date else { return "时间未知" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private func size(_ bytes: UInt64?) -> String {
        guard let bytes else { return "大小未知" }
        return DashboardFormat.bytes(bytes)
    }

    private func outcomeColor(_ outcome: AISessionCleanupOutcome) -> Color {
        switch outcome {
        case .movedToTrash: return .green
        case .blocked, .failed: return .orange
        }
    }
}
