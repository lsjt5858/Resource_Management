import SwiftUI

/// F127 · 已删除对话的 Codex 图片清理界面。
/// 预览只显示合成文件夹且禁用操作；实时模式只处理会话索引中不存在的 generated_images 会话目录。
struct CodexImageCleanupView: View {
    let preview: Bool

    var body: some View {
        if preview {
            CodexImageCleanupContent(
                preview: true,
                folders: Self.sampleFolders,
                selected: [],
                outcomes: [:],
                incomplete: [],
                notice: nil,
                onScan: {},
                onToggle: { _ in },
                onMove: {}
            )
        } else {
            CodexImageCleanupLiveContent()
        }
    }

    private static let sampleFolders = [
        CodexOrphanImageFolder(
            id: ".codex/generated_images/example-deleted-session",
            sessionID: "example-deleted-session",
            relativePath: ".codex/generated_images/example-deleted-session",
            fileCount: 2,
            logicalBytes: 512_000,
            lastModified: Date(timeIntervalSince1970: 1_760_000_000)
        )
    ]
}

@MainActor
private struct CodexImageCleanupLiveContent: View {
    @ObservedObject private var controller = CodexImageCleanupController.shared
    @State private var selected: Set<String> = []
    @State private var notice: String?
    @State private var showConfirm = false

    var body: some View {
        CodexImageCleanupContent(
            preview: false,
            folders: controller.folders,
            selected: selected,
            outcomes: controller.outcomes,
            incomplete: controller.incomplete,
            notice: notice,
            onScan: {
                controller.refresh()
                selected = []
                notice = controller.folders.isEmpty ? "未发现已删除对话留下的 Codex 图片目录。" : nil
            },
            onToggle: { id in
                if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
            },
            onMove: {
                guard !selected.isEmpty else { return }
                showConfirm = true
            }
        )
        .confirmationDialog(
            "清理已删除对话的 Codex 图片？",
            isPresented: $showConfirm,
            titleVisibility: .visible
        ) {
            Button("移到废纸篓", role: .destructive) {
                let result = controller.execute(selectedIDs: selected, confirmed: true)
                let moved = result.filter { $0.value == .movedToTrash }.count
                notice = "已移到废纸篓 \(moved) 个图片目录。"
                selected = []
                showConfirm = false
            }
            Button("取消", role: .cancel) { showConfirm = false }
        } message: {
            Text("只会把 ~/.codex/generated_images 下对应会话索引中不存在的图片目录移到废纸篓，可从废纸篓恢复；若会话仍存在或扫描不完整则不会列出。")
        }
    }
}

private struct CodexImageCleanupContent: View {
    let preview: Bool
    let folders: [CodexOrphanImageFolder]
    let selected: Set<String>
    let outcomes: [String: CodexImageCleanupOutcome]
    let incomplete: [String]
    let notice: String?
    let onScan: () -> Void
    let onToggle: (String) -> Void
    let onMove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("已删除对话的 Codex 图片").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                Button("移到废纸篓所选（\(selected.count)）", action: onMove)
                    .disabled(preview || selected.isEmpty)
                    .accessibilityIdentifier("ai.codexImages.move")
            }
            Text("只处理 ~/.codex/generated_images/<session-id>/ 且会话索引中不存在的图片目录；不读取对话正文；引用检查不完整时不列候选；确认后移到废纸篓。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("扫描已删除对话的 Codex 图片", action: onScan)
                    .disabled(preview)
                    .accessibilityIdentifier("ai.codexImages.scan")
            }
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("ai.codexImages.notice")
            }
            if folders.isEmpty {
                Text(preview ? "预览样例：不读取本机 Codex 目录。" : "未发现已删除对话留下的 Codex 图片目录。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(folders) { folder in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Button {
                            onToggle(folder.id)
                        } label: {
                            Image(systemName: selected.contains(folder.id) ? "checkmark.square.fill" : "square")
                        }
                        .buttonStyle(.plain)
                        .disabled(preview)
                        .accessibilityIdentifier("ai.codexImages.select.\(folder.id)")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(folder.sessionID).font(.callout.weight(.medium))
                            Text("~/" + folder.relativePath)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text("\(folder.fileCount) 个文件 · \(DashboardFormat.bytes(folder.logicalBytes)) · 最近修改：\(dateText(folder.lastModified))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            if let outcome = outcomes[folder.id] {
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
        .accessibilityIdentifier("ai.codexImages.section")
    }

    private func dateText(_ date: Date?) -> String {
        guard let date else { return "时间未知" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private func outcomeColor(_ outcome: CodexImageCleanupOutcome) -> Color {
        switch outcome {
        case .movedToTrash: return .green
        case .blocked, .failed: return .orange
        }
    }
}
