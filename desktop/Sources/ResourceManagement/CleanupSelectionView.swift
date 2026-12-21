import ResourceCore
import SwiftUI

/// F041 · 磁盘分析多选清理区。
/// 预览只展示合成目标且禁用操作；实时模式仅对本次最大文件列表中的家目录目标执行。
struct CleanupSelectionView: View {
    let files: [DiskReport.LargeFile]
    let preview: Bool

    var body: some View {
        if preview {
            CleanupSelectionContent(
                preview: true,
                targets: Self.sampleTargets,
                selected: [],
                outcomes: [:],
                notice: nil,
                onToggle: { _ in },
                onMove: {},
                onPermanent: {}
            )
        } else {
            CleanupSelectionLiveContent(files: files)
        }
    }

    private static let sampleTargets = [
        CleanupSelectionTarget(
            id: "/Users/example/Documents/旧归档.bin",
            name: "旧归档.bin",
            path: "/Users/example/Documents/旧归档.bin",
            isInTrash: false
        ),
        CleanupSelectionTarget(
            id: "/Users/example/.Trash/旧副本.bin",
            name: "旧副本.bin",
            path: "/Users/example/.Trash/旧副本.bin",
            isInTrash: true
        )
    ]
}

@MainActor
private struct CleanupSelectionLiveContent: View {
    let files: [DiskReport.LargeFile]
    @ObservedObject private var controller = CleanupSelectionController.shared
    @State private var selected: Set<String> = []
    @State private var outcomes: [String: CleanupSelectionOutcome] = [:]
    @State private var notice: String?
    @State private var showMoveConfirm = false
    @State private var showPermanentConfirm = false

    private var targets: [CleanupSelectionTarget] {
        controller.targets(from: files)
    }

    private var normalSelected: [CleanupSelectionTarget] {
        targets.filter { selected.contains($0.id) && !$0.isInTrash }
    }

    private var trashSelected: [CleanupSelectionTarget] {
        targets.filter { selected.contains($0.id) && $0.isInTrash }
    }

    var body: some View {
        CleanupSelectionContent(
            preview: false,
            targets: targets,
            selected: selected,
            outcomes: outcomes,
            notice: notice,
            onToggle: { id in
                if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
            },
            onMove: {
                guard !normalSelected.isEmpty else { return }
                showMoveConfirm = true
            },
            onPermanent: {
                guard !trashSelected.isEmpty else { return }
                showPermanentConfirm = true
            }
        )
        .onChange(of: files.map(\.id)) { _, _ in
            selected.formIntersection(Set(targets.map(\.id)))
            outcomes = [:]
            notice = nil
        }
        .confirmationDialog(
            "移到废纸篓？",
            isPresented: $showMoveConfirm,
            titleVisibility: .visible
        ) {
            Button("移到废纸篓", role: .destructive) {
                let result = controller.execute(
                    targets: normalSelected,
                    confirmed: true
                )
                outcomes.merge(result) { _, new in new }
                notice = summary(result)
                selected.subtract(normalSelected.map(\.id))
                showMoveConfirm = false
            }
            Button("取消", role: .cancel) { showMoveConfirm = false }
        } message: {
            Text("将把 \(normalSelected.count) 项移到废纸篓，可从废纸篓恢复；系统顶层与家目录不会被删除。")
        }
        .confirmationDialog(
            "永久删除废纸篓内所选项目？",
            isPresented: $showPermanentConfirm,
            titleVisibility: .visible
        ) {
            Button("永久删除", role: .destructive) {
                let result = controller.execute(
                    targets: trashSelected,
                    confirmed: true,
                    permanentDeleteIDs: Set(trashSelected.map(\.id)),
                    permanentDeleteConfirmed: true
                )
                outcomes.merge(result) { _, new in new }
                notice = summary(result)
                selected.subtract(trashSelected.map(\.id))
                showPermanentConfirm = false
            }
            Button("取消", role: .cancel) { showPermanentConfirm = false }
        } message: {
            Text("将永久删除废纸篓内 \(trashSelected.count) 项，无法恢复；仅处理已在废纸篓中的项目。")
        }
    }

    private func summary(_ result: [String: CleanupSelectionOutcome]) -> String {
        var moved = 0, deleted = 0, blocked = 0, failed = 0
        for outcome in result.values {
            switch outcome {
            case .movedToTrash: moved += 1
            case .permanentlyDeleted: deleted += 1
            case .keptInTrash: break
            case .blocked: blocked += 1
            case .failed: failed += 1
            }
        }
        var parts: [String] = []
        if moved > 0 { parts.append("移到废纸篓 \(moved) 项") }
        if deleted > 0 { parts.append("永久删除 \(deleted) 项") }
        if blocked > 0 { parts.append("阻止 \(blocked) 项") }
        if failed > 0 { parts.append("失败 \(failed) 项") }
        return parts.isEmpty ? "未执行任何操作。" : parts.joined(separator: " · ")
    }
}

private struct CleanupSelectionContent: View {
    let preview: Bool
    let targets: [CleanupSelectionTarget]
    let selected: Set<String>
    let outcomes: [String: CleanupSelectionOutcome]
    let notice: String?
    let onToggle: (String) -> Void
    let onMove: () -> Void
    let onPermanent: () -> Void

    private var normalCount: Int {
        targets.filter { selected.contains($0.id) && !$0.isInTrash }.count
    }

    private var trashCount: Int {
        targets.filter { selected.contains($0.id) && $0.isInTrash }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("多选清理").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                Button("移到废纸篓（\(normalCount)）", action: onMove)
                    .disabled(preview || normalCount == 0)
                    .accessibilityIdentifier("analyze.cleanupSelection.move")
                Button("永久删除废纸篓内所选（\(trashCount)）", action: onPermanent)
                    .disabled(preview || trashCount == 0)
                    .accessibilityIdentifier("analyze.cleanupSelection.permanent")
            }
            Text("仅处理本次最大文件列表中家目录内的目标；普通目标确认后移到废纸篓，已在废纸篓中的项目需独立确认永久删除；系统路径、家目录自身与重复目标会被阻止。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("analyze.cleanupSelection.notice")
            }
            if targets.isEmpty {
                Text(preview ? "预览样例：不读取本机目录。" : "本次结果没有可多选清理的大文件。")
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
                        .accessibilityIdentifier("analyze.cleanupSelection.select.\(target.id)")
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(target.name).font(.callout.weight(.medium)).lineLimit(1)
                                if target.isInTrash {
                                    Text("已在废纸篓")
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                            }
                            Text(target.path)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if let outcome = outcomes[target.id] {
                                Text(outcome.title)
                                    .font(.caption)
                                    .foregroundStyle(outcomeColor(outcome))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary))
        .accessibilityIdentifier("analyze.cleanupSelection.section")
    }

    private func outcomeColor(_ outcome: CleanupSelectionOutcome) -> Color {
        switch outcome {
        case .movedToTrash, .permanentlyDeleted: return .green
        case .keptInTrash: return .secondary
        case .blocked, .failed: return .orange
        }
    }
}
