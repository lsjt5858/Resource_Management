import SwiftUI

/// F128 · 工具数据库压缩界面。
/// 预览只显示合成数据库且禁用操作；实时模式只读检查固定工具数据库，确认后先备份再 VACUUM。
struct AIToolDatabaseVacuumView: View {
    let preview: Bool

    var body: some View {
        if preview {
            AIToolDatabaseVacuumContent(
                preview: true,
                entries: Self.sampleEntries,
                outcomes: [:],
                notice: nil,
                onScan: {},
                onVacuum: { _ in }
            )
        } else {
            AIToolDatabaseVacuumLiveContent()
        }
    }

    private static let sampleEntries = [
        AIToolDatabaseEntry(
            id: "cursor.global",
            tool: .cursor,
            label: "Cursor 全局状态数据库",
            relativePath: "Library/Application Support/Cursor/User/globalStorage/state.vscdb",
            fileBytes: 86_000_000,
            pageCount: 21000,
            freelistCount: 1800,
            freeBytes: 7_372_800,
            state: .ready
        ),
        AIToolDatabaseEntry(
            id: "codex.state_1.sqlite",
            tool: .codex,
            label: "Codex 状态数据库（state_1.sqlite）",
            relativePath: ".codex/state_1.sqlite",
            fileBytes: 12_000_000,
            pageCount: 3000,
            freelistCount: 0,
            freeBytes: 0,
            state: .healthy
        )
    ]
}

@MainActor
private struct AIToolDatabaseVacuumLiveContent: View {
    @ObservedObject private var controller = AIToolDatabaseVacuumController.shared
    @State private var pendingID: String?
    @State private var notice: String?

    var body: some View {
        AIToolDatabaseVacuumContent(
            preview: false,
            entries: controller.entries,
            outcomes: controller.outcomes,
            notice: notice ?? controller.lastMessage,
            onScan: {
                controller.refresh()
                notice = controller.entries.isEmpty ? "未发现固定路径中的 Cursor 或 Codex 状态数据库。" : nil
            },
            onVacuum: { id in
                pendingID = id
            }
        )
        .confirmationDialog(
            "压缩工具数据库？",
            isPresented: Binding(
                get: { pendingID != nil },
                set: { if !$0 { pendingID = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("压缩数据库", role: .destructive) {
                guard let id = pendingID else { return }
                let outcome = controller.vacuum(id: id, confirmed: true)
                notice = outcome.title
                pendingID = nil
            }
            Button("取消", role: .cancel) { pendingID = nil }
        } message: {
            Text("不删除任何对话，只释放数据库空闲空间；压缩前会创建恢复副本。请先退出 Cursor 或 Codex；若仍在运行会被阻止。")
        }
    }
}

private struct AIToolDatabaseVacuumContent: View {
    let preview: Bool
    let entries: [AIToolDatabaseEntry]
    let outcomes: [String: AIToolDatabaseVacuumOutcome]
    let notice: String?
    let onScan: () -> Void
    let onVacuum: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("工具数据库压缩").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                Button("检查工具数据库", action: onScan)
                    .disabled(preview)
                    .accessibilityIdentifier("ai.databaseVacuum.scan")
            }
            Text("固定检查 Cursor 全局状态数据库与 Codex state_*.sqlite；只读检查空闲页，确认后先创建恢复副本再执行 VACUUM，不删除任何对话，需先退出对应工具。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("ai.databaseVacuum.notice")
            }
            if entries.isEmpty {
                Text(preview ? "预览样例：不读取本机工具数据库。" : "尚未检查。点击「检查工具数据库」查看固定路径中的 Cursor 与 Codex 状态数据库。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(entries) { entry in
                    entryRow(entry)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary))
        .accessibilityIdentifier("ai.databaseVacuum.section")
    }

    private func entryRow(_ entry: AIToolDatabaseEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(entry.label).font(.callout.weight(.medium))
                Spacer(minLength: 8)
                Text(entry.state.label)
                    .font(.caption)
                    .foregroundStyle(entry.canVacuum ? Color.orange : Color.secondary)
                Button("压缩数据库…") { onVacuum(entry.id) }
                    .controlSize(.small)
                    .disabled(preview || !entry.canVacuum)
                    .accessibilityIdentifier("ai.databaseVacuum.vacuum.\(entry.id)")
            }
            Text("~/" + entry.relativePath)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if entry.pageCount > 0 {
                Text("大小 \(DashboardFormat.bytes(entry.fileBytes)) · 空闲页 \(entry.freelistCount)/\(entry.pageCount) · 空闲约 \(DashboardFormat.bytes(entry.freeBytes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("大小 \(DashboardFormat.bytes(entry.fileBytes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let outcome = outcomes[entry.id] {
                Text(outcome.title)
                    .font(.caption)
                    .foregroundStyle(outcomeColor(outcome))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
    }

    private func outcomeColor(_ outcome: AIToolDatabaseVacuumOutcome) -> Color {
        switch outcome {
        case .completed: return .green
        case .blocked, .failed: return .orange
        }
    }
}
