import SwiftUI

/// F141 · 失效登录项清理界面。
/// 预览只使用合成样例；实时模式真实检查 launchd 配置并可将当前用户失效项移到废纸篓。
struct BrokenLoginItemCleanupView: View {
    let preview: Bool

    var body: some View {
        if preview {
            BrokenLoginItemContent(
                preview: true,
                report: Self.sampleReport,
                outcomes: [:],
                lastError: nil,
                onScan: {},
                onRemove: { _ in }
            )
        } else {
            BrokenLoginItemLiveContent()
        }
    }

    private static let sampleReport = BrokenLoginItemReport(
        candidates: [
            BrokenLoginItem(
                id: "/示例用户/Library/LaunchAgents/dev.example.broken.plist",
                domain: .userAgent,
                label: "dev.example.broken",
                fileName: "dev.example.broken.plist",
                plistPath: "/示例用户/Library/LaunchAgents/dev.example.broken.plist",
                programPath: "/示例用户/Applications/MissingHelper.app/Contents/MacOS/MissingHelper"
            )
        ],
        skipped: [
            SkippedBrokenLoginItem(fileName: "dev.example.volume.plist", reason: "外接卷未挂载或无法读取，已跳过。")
        ],
        checked: 2,
        malformed: 0,
        unreadable: 0,
        skippedUnverifiable: 0,
        incomplete: []
    )
}

@MainActor
private struct BrokenLoginItemLiveContent: View {
    @ObservedObject private var controller = BrokenLoginItemCleanupController.shared
    @State private var pendingRemoval: BrokenLoginItem?

    var body: some View {
        BrokenLoginItemContent(
            preview: false,
            report: controller.report,
            outcomes: controller.outcomes,
            lastError: controller.lastError,
            onScan: { controller.scan() },
            onRemove: { pendingRemoval = $0 }
        )
        .confirmationDialog(
            "将失效登录项移到废纸篓？",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingRemoval
        ) { item in
            Button("移到废纸篓", role: .destructive) {
                _ = controller.remove(item)
                pendingRemoval = nil
            }
            Button("取消", role: .cancel) {
                pendingRemoval = nil
            }
        } message: { item in
            Text("会尝试停止 \(item.label ?? item.fileName) 的当前服务，并把 \(item.fileName) 移到废纸篓；可从废纸篓恢复。")
        }
    }
}

private struct BrokenLoginItemContent: View {
    let preview: Bool
    let report: BrokenLoginItemReport?
    let outcomes: [String: BrokenLoginItemOutcome]
    let lastError: String?
    let onScan: () -> Void
    let onRemove: (BrokenLoginItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("失效登录项清理").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                Button("检查失效登录项", action: onScan)
                    .disabled(preview)
                    .accessibilityIdentifier("maintenance.brokenLogin.scan")
            }
            Text("只检查 launchd 配置中程序路径已失效的项；仅当前用户 LaunchAgents 可移到废纸篓，外接卷未挂载或不可读时跳过，本机与系统服务受限；不执行被引用程序。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let lastError {
                Text(lastError)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("maintenance.brokenLogin.error")
            }

            if let report {
                reportView(report)
            } else {
                Text(preview ? "预览不读取本机 plist。" : "尚未检查。点击「检查失效登录项」开始只读扫描。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary))
        .accessibilityIdentifier("maintenance.brokenLogin.section")
    }

    @ViewBuilder
    private func reportView(_ report: BrokenLoginItemReport) -> some View {
        Text("已检查 \(report.checked) 项 · 失效候选 \(report.candidates.count) 项 · 跳过 \(report.skipped.count) 项 · 损坏 \(report.malformed) 项 · 不可读 \(report.unreadable) 项")
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .accessibilityIdentifier("maintenance.brokenLogin.summary")

        if report.candidates.isEmpty {
            Text("未发现可由当前用户清理的失效登录项。")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(report.candidates) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.label ?? item.fileName).font(.callout.weight(.medium))
                            Text(item.fileName).font(.caption.monospaced()).foregroundStyle(.secondary)
                            Text("程序路径：\(item.programPath)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if let outcome = outcomes[item.id] {
                                Text(outcome.title)
                                    .font(.caption)
                                    .foregroundStyle(outcomeColor(outcome))
                            }
                        }
                        Spacer(minLength: 10)
                        Button("移到废纸篓") { onRemove(item) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(preview)
                            .accessibilityIdentifier("maintenance.brokenLogin.remove.\(item.fileName)")
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }

        if !report.skipped.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text("已跳过").font(.caption.weight(.semibold))
                ForEach(Array(report.skipped.enumerated()), id: \.offset) { _, skipped in
                    Text("· \(skipped.fileName)：\(skipped.reason)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        if !report.incomplete.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text("检查不完整").font(.caption.weight(.semibold))
                ForEach(report.incomplete, id: \.self) { issue in
                    Text("· \(issue)").font(.caption)
                }
            }
            .foregroundStyle(.orange)
        }
    }

    private func outcomeColor(_ outcome: BrokenLoginItemOutcome) -> Color {
        switch outcome {
        case .completed: return .green
        case .failed: return .orange
        case .restricted: return .secondary
        }
    }
}
