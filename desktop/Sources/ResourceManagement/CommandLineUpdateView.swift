import SwiftUI

/// F032 / F033 · Homebrew formula 更新检测与队列升级真实界面。
/// 预览只显示合成长列表；实时模式按需运行 brew 检测并执行升级。
struct CommandLineUpdateView: View {
    let preview: Bool

    var body: some View {
        if preview {
            CommandLineUpdateContent(
                preview: true,
                items: Self.sampleItems,
                selected: ["git"],
                outcomes: [:],
                isLoading: false,
                isRunningQueue: false,
                lastMessage: nil,
                detection: .checked,
                onRefresh: {},
                onToggleSelection: { _ in },
                onSelectAll: {},
                onClearSelection: {},
                onUpgrade: { _ in },
                onUpgradeSelected: {},
                onRetryFailed: {}
            )
        } else {
            CommandLineUpdateLiveContent()
        }
    }

    private static let sampleItems = [
        CommandLineUpdateItem(name: "git", installedVersions: ["2.42.0"], currentVersion: "2.44.0"),
        CommandLineUpdateItem(name: "jq", installedVersions: ["1.7"], currentVersion: "1.7.1")
    ]
}

@MainActor
private struct CommandLineUpdateLiveContent: View {
    @ObservedObject private var controller = CommandLineUpdateController.shared

    var body: some View {
        CommandLineUpdateContent(
            preview: false,
            items: controller.items,
            selected: controller.selected,
            outcomes: controller.outcomes,
            isLoading: controller.isLoading || controller.knownToolsBusy,
            isRunningQueue: controller.isRunningQueue,
            lastMessage: controller.lastMessage,
            detection: controller.detection,
            onRefresh: {
                Task { await controller.checkKnownTools(); await controller.refresh() }
            },
            onToggleSelection: { controller.toggleSelection($0) },
            onSelectAll: { controller.selectAll() },
            onClearSelection: { controller.clearSelection() },
            onUpgrade: { item in
                Task { _ = await controller.upgrade(item) }
            },
            onUpgradeSelected: {
                Task { await controller.upgradeSelected() }
            },
            onRetryFailed: {
                Task { await controller.retryFailed() }
            }
        )
    }
}

private struct CommandLineUpdateContent: View {
    let preview: Bool
    let items: [CommandLineUpdateItem]
    let selected: Set<String>
    let outcomes: [String: CommandLineUpdateOutcome]
    let isLoading: Bool
    let isRunningQueue: Bool
    let lastMessage: String?
    let detection: CommandLineUpdateController.Detection
    let onRefresh: () -> Void
    let onToggleSelection: (CommandLineUpdateItem) -> Void
    let onSelectAll: () -> Void
    let onClearSelection: () -> Void
    let onUpgrade: (CommandLineUpdateItem) -> Void
    let onUpgradeSelected: () -> Void
    let onRetryFailed: () -> Void

    private var hasFailed: Bool {
        outcomes.values.contains { outcome in
            switch outcome {
            case .failed, .blocked: return true
            case .completed, .skipped: return false
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("命令行工具").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                if isLoading || isRunningQueue {
                    ProgressView().controlSize(.small)
                }
                Button(detection == .failed ? "重试检测" : "检测可更新项", action: onRefresh)
                    .disabled(preview || isLoading || isRunningQueue)
                    .accessibilityIdentifier("updates.brew.refresh")
                Button("升级所选", action: onUpgradeSelected)
                    .buttonStyle(.borderedProminent)
                    .disabled(preview || selected.isEmpty || isLoading || isRunningQueue)
                    .accessibilityIdentifier("updates.brew.upgradeSelected")
                Button("重试失败项", action: onRetryFailed)
                    .disabled(preview || !hasFailed || isLoading || isRunningQueue)
                    .accessibilityIdentifier("updates.brew.retryFailed")
            }
            Text("按安装来源更新 Codex、Android 平台工具和 Homebrew formula；失败项可单独或批量重试。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let lastMessage {
                Text(lastMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("updates.brew.message")
            }

            if items.isEmpty {
                if detection == .idle && !isLoading {
                    Text("尚未检查命令行工具。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                } else if detection == .checked && lastMessage == nil {
                    Text("当前没有待升级的工具。").font(.callout).foregroundStyle(.secondary)
                }
            } else {
                if detection == .failed {
                    Text("以下是上次成功检测的清单。").font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    Button("全选", action: onSelectAll)
                        .buttonStyle(.link)
                        .font(.caption)
                        .disabled(preview)
                    Button("清空选择", action: onClearSelection)
                        .buttonStyle(.link)
                        .font(.caption)
                        .disabled(preview || selected.isEmpty)
                    Spacer(minLength: 8)
                    Text("已选 \(selected.count) / \(items.count) 项")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(items) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Button {
                                onToggleSelection(item)
                            } label: {
                                Image(systemName: selected.contains(item.name) ? "checkmark.square.fill" : "square")
                            }
                            .buttonStyle(.plain)
                            .disabled(preview || isRunningQueue)
                            .accessibilityIdentifier("updates.brew.select.\(item.name)")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name).font(.callout.weight(.medium))
                                Text("已安装 \(item.installedDescription) → 最新 \(item.currentVersion.isEmpty ? "未知" : item.currentVersion)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let outcome = outcomes[item.name] {
                                    Text(outcome.title)
                                        .font(.caption)
                                        .foregroundStyle(outcomeColor(outcome))
                                }
                            }
                            Spacer(minLength: 10)
                            Button("升级") { onUpgrade(item) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(preview || isLoading || isRunningQueue)
                                .accessibilityIdentifier("updates.brew.upgrade.\(item.name)")
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary))
        .accessibilityIdentifier("updates.brew.section")
    }

    private func outcomeColor(_ outcome: CommandLineUpdateOutcome) -> Color {
        switch outcome {
        case .completed: return .green
        case .failed: return .orange
        case .blocked: return .orange
        case .skipped: return .secondary
        }
    }
}
