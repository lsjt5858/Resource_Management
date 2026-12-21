import SwiftUI

/// F158 · 闲置 AI 工具卸载界面。
/// 预览只显示合成工具且禁用操作；实时模式检测固定 AI 应用，由用户选择是否连同独有/共用数据移除。
struct AIToolUninstallView: View {
    let preview: Bool

    var body: some View {
        if preview {
            AIToolUninstallContent(
                preview: true,
                installations: Self.sampleInstallations,
                selectedTargets: [:],
                confirmed: [],
                running: [],
                outcomes: [:],
                notice: nil,
                onScan: {},
                onToggleTarget: { _, _ in },
                onConfirm: { _, _ in },
                onUninstall: { _ in }
            )
        } else {
            AIToolUninstallLiveContent()
        }
    }

    private static let sampleInstallations = [
        AIToolInstallation(tool: .claudeDesktop, appPath: "/Applications/Claude.app"),
        AIToolInstallation(tool: .cursor, appPath: "/Applications/Cursor.app")
    ]
}

@MainActor
private struct AIToolUninstallLiveContent: View {
    @ObservedObject private var controller = AIToolUninstallController.shared
    @State private var pendingTool: AIToolUninstallTool?
    @State private var notice: String?

    var body: some View {
        AIToolUninstallContent(
            preview: false,
            installations: controller.installations,
            selectedTargets: controller.selectedDataTargets,
            confirmed: controller.confirmedToolIDs,
            running: controller.runningToolIDs,
            outcomes: controller.outcomes,
            notice: notice ?? controller.lastMessage,
            onScan: {
                controller.refresh()
                notice = controller.installations.isEmpty ? "未在允许的应用程序目录中发现 Claude Desktop、Codex、Cursor 或 Ollama。" : nil
            },
            onToggleTarget: { tool, targetID in
                controller.toggleDataTarget(targetID, for: tool)
            },
            onConfirm: { tool, value in
                controller.setConfirmed(value, for: tool)
            },
            onUninstall: { tool in
                pendingTool = tool
            }
        )
        .confirmationDialog(
            "卸载 \(pendingTool?.label ?? "AI 工具")？",
            isPresented: Binding(
                get: { pendingTool != nil },
                set: { if !$0 { pendingTool = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("移到废纸篓", role: .destructive) {
                guard let tool = pendingTool else { return }
                let outcome = controller.execute(tool: tool, confirmed: true)
                notice = outcome.title
                pendingTool = nil
            }
            Button("取消", role: .cancel) { pendingTool = nil }
        } message: {
            if let tool = pendingTool {
                let targets = controller.selectedTargets(for: tool)
                Text(targets.isEmpty
                     ? "仅把 \(tool.label) 应用程序移到废纸篓，保留全部数据；可从废纸篓恢复。"
                     : "会把 \(tool.label) 应用程序及所选 \(targets.count) 个数据目标移到废纸篓；共用数据可能影响其他工具，可从废纸篓恢复。")
            }
        }
    }
}

private struct AIToolUninstallContent: View {
    let preview: Bool
    let installations: [AIToolInstallation]
    let selectedTargets: [String: Set<String>]
    let confirmed: Set<String>
    let running: Set<String>
    let outcomes: [String: AIToolUninstallOutcome]
    let notice: String?
    let onScan: () -> Void
    let onToggleTarget: (AIToolUninstallTool, String) -> Void
    let onConfirm: (AIToolUninstallTool, Bool) -> Void
    let onUninstall: (AIToolUninstallTool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("闲置 AI 工具卸载").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                Button("检查已安装 AI 工具", action: onScan)
                    .disabled(preview)
                    .accessibilityIdentifier("ai.toolUninstall.scan")
            }
            Text("固定识别 Claude Desktop、Codex、Cursor、Ollama 应用；可仅卸载程序并保留数据，或连同所选独有/共用数据一起移到废纸篓；不会自动判断闲置状态，由用户选择工具；运行中的应用会被阻止。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("ai.toolUninstall.notice")
            }
            if installations.isEmpty {
                Text(preview ? "预览样例：不读取本机应用目录。" : "尚未检查。点击「检查已安装 AI 工具」查看允许目录中的固定 AI 应用。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(installations) { installation in
                    toolRow(installation)
                }
            }
            let outcomeList = outcomes.sorted { $0.key < $1.key }
            if !outcomeList.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("最近结果").font(.caption.weight(.semibold))
                    ForEach(outcomeList, id: \.key) { key, outcome in
                        Text("\(AIToolUninstallTool(rawValue: key)?.label ?? key)：\(outcome.title)")
                            .font(.caption)
                            .foregroundStyle(outcomeColor(outcome))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityIdentifier("ai.toolUninstall.results")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary))
        .accessibilityIdentifier("ai.toolUninstall.section")
    }

    private func toolRow(_ installation: AIToolInstallation) -> some View {
        let tool = installation.tool
        let targets = AIToolUninstallController.dataTargets(for: tool)
        let selected = selectedTargets[tool.rawValue] ?? []
        let isRunning = running.contains(tool.rawValue)
        let isConfirmed = confirmed.contains(tool.rawValue)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(tool.label).font(.callout.weight(.medium))
                if isRunning {
                    Text("正在运行")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
                Spacer(minLength: 8)
                Button("卸载…") { onUninstall(tool) }
                    .controlSize(.small)
                    .disabled(preview || isRunning || !isConfirmed)
                    .accessibilityIdentifier("ai.toolUninstall.uninstall.\(tool.rawValue)")
            }
            Text(installation.appPath)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Text("数据目标（不选则仅卸载程序并保留数据）").font(.caption.weight(.semibold))
            ForEach(targets) { target in
                Button {
                    onToggleTarget(tool, target.id)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: selected.contains(target.id) ? "checkmark.square.fill" : "square")
                        VStack(alignment: .leading, spacing: 1) {
                            Text(target.label)
                                .font(.caption)
                            Text("~/" + target.id)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if target.isShared {
                                Text("共用数据：移除可能影响其他使用该目录的工具。")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(preview)
                .accessibilityIdentifier("ai.toolUninstall.target.\(tool.rawValue).\(target.id)")
            }
            Toggle(
                "已确认卸载 \(tool.label)",
                isOn: Binding(
                    get: { isConfirmed },
                    set: { onConfirm(tool, $0) }
                )
            )
            .disabled(preview)
            .accessibilityIdentifier("ai.toolUninstall.confirm.\(tool.rawValue)")
            if let outcome = outcomes[tool.rawValue] {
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

    private func outcomeColor(_ outcome: AIToolUninstallOutcome) -> Color {
        switch outcome {
        case .uninstalled: return .green
        case .blocked, .failed: return .orange
        }
    }
}
