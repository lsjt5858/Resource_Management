import SwiftUI

/// F125 · Codex 项目文件夹清理界面。
/// 预览只显示合成文件夹且禁用操作；实时模式只扫描 ~/Documents/Codex 下两级文件夹。
struct CodexProjectCleanupView: View {
    let preview: Bool

    var body: some View {
        if preview {
            CodexProjectCleanupContent(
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
            CodexProjectCleanupLiveContent()
        }
    }

    private static let sampleFolders = [
        CodexProjectFolder(
            id: "Documents/Codex/2026-10-18/example-chat",
            name: "example-chat",
            relativePath: "Documents/Codex/2026-10-18/example-chat",
            lastModified: Date(timeIntervalSince1970: 1_760_000_000),
            logicalBytes: 128_000,
            isPartial: false
        )
    ]
}

@MainActor
private struct CodexProjectCleanupLiveContent: View {
    @ObservedObject private var controller = CodexProjectCleanupController.shared
    @State private var selected: Set<String> = []
    @State private var notice: String?
    @State private var showConfirm = false

    var body: some View {
        CodexProjectCleanupContent(
            preview: false,
            folders: controller.folders,
            selected: selected,
            outcomes: controller.outcomes,
            incomplete: controller.incomplete,
            notice: notice,
            onScan: {
                controller.refresh()
                selected = []
                notice = controller.folders.isEmpty ? "未发现 Documents/Codex 下的项目或对话文件夹。" : nil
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
            "清理所选 Codex 项目文件夹？",
            isPresented: $showConfirm,
            titleVisibility: .visible
        ) {
            Button("移到废纸篓", role: .destructive) {
                let result = controller.execute(selectedIDs: selected, confirmed: true)
                let moved = result.filter { $0.value == .movedToTrash }.count
                notice = "已移到废纸篓 \(moved) 个文件夹。"
                selected = []
                showConfirm = false
            }
            Button("取消", role: .cancel) { showConfirm = false }
        } message: {
            Text("只处理 ~/Documents/Codex 下按日期与项目/对话创建的两级文件夹；会移到废纸篓并可恢复，不读取文件内容。若其中包含重要输出请先检查。")
        }
    }
}

private struct CodexProjectCleanupContent: View {
    let preview: Bool
    let folders: [CodexProjectFolder]
    let selected: Set<String>
    let outcomes: [String: CodexProjectCleanupOutcome]
    let incomplete: [String]
    let notice: String?
    let onScan: () -> Void
    let onToggle: (String) -> Void
    let onMove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Codex 项目文件夹").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                Button("移到废纸篓所选（\(selected.count)）", action: onMove)
                    .disabled(preview || selected.isEmpty)
                    .accessibilityIdentifier("ai.codexProjects.move")
            }
            Text("只扫描 ~/Documents/Codex 下按日期与项目/对话创建的两级文件夹，不读取文件内容；确认后移到废纸篓，可从废纸篓恢复。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("扫描 Codex 项目文件夹", action: onScan)
                    .disabled(preview)
                    .accessibilityIdentifier("ai.codexProjects.scan")
            }
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("ai.codexProjects.notice")
            }
            if folders.isEmpty {
                Text(preview ? "预览样例：不读取本机 Documents 目录。" : "尚未发现 Codex 项目或对话文件夹。点击「扫描 Codex 项目文件夹」检查。")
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
                        .accessibilityIdentifier("ai.codexProjects.select.\(folder.id)")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(folder.name).font(.callout.weight(.medium))
                            Text("~/" + folder.relativePath)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text("最近修改：\(dateText(folder.lastModified)) · \(sizeText(folder))")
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
        .accessibilityIdentifier("ai.codexProjects.section")
    }

    private func dateText(_ date: Date?) -> String {
        guard let date else { return "时间未知" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private func sizeText(_ folder: CodexProjectFolder) -> String {
        guard let bytes = folder.logicalBytes else { return "大小未知" }
        let base = DashboardFormat.bytes(bytes)
        return folder.isPartial ? "至少 \(base)（部分）" : base
    }

    private func outcomeColor(_ outcome: CodexProjectCleanupOutcome) -> Color {
        switch outcome {
        case .movedToTrash: return .green
        case .blocked, .failed: return .orange
        }
    }
}
