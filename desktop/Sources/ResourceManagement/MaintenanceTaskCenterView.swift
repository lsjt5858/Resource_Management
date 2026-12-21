import ResourceCore
import SwiftUI

/// F042 · 维护任务与结果报告真实界面。
/// 预览只显示合成报告；实时模式运行固定维护任务集合并按四组展示结果。
struct MaintenanceTaskCenterView: View {
    let preview: Bool

    var body: some View {
        if preview {
            MaintenanceTaskCenterContent(
                preview: true,
                report: Self.sampleReport,
                isRunning: false,
                onRun: {}
            )
        } else {
            MaintenanceTaskCenterLiveContent()
        }
    }

    private static let sampleReport = MaintenanceReport.Report(results: [
        .init(id: "quicklook.thumbnails", title: "重建快速查看缓存", group: .quickLookMemory, outcome: .completed),
        .init(id: "memory.release", title: "释放闲置物理内存", group: .quickLookMemory, outcome: .notNeeded, detail: "内存压力正常（空闲 77%），未执行释放。"),
        .init(id: "search.spotlight", title: "刷新 Spotlight 界面", group: .search, outcome: .completed),
        .init(id: "database.check", title: "检查数据库可压缩空间", group: .database, outcome: .notNeeded, detail: "未发现可压缩数据库。"),
        .init(id: "system.notifications", title: "刷新通知中心界面", group: .systemMaintenance, outcome: .completed),
        .init(id: "system.inputMethod", title: "刷新输入法切换", group: .systemMaintenance, outcome: .skipped, detail: "相关进程未运行，无需刷新")
    ])
}

@MainActor
private struct MaintenanceTaskCenterLiveContent: View {
    @ObservedObject private var controller = MaintenanceTaskCenterController.shared
    @State private var confirming = false

    var body: some View {
        MaintenanceTaskCenterContent(
            preview: false,
            report: controller.report,
            isRunning: controller.isRunning,
            onRun: { confirming = true }
        )
        .confirmationDialog(
            "运行维护任务？",
            isPresented: $confirming,
            titleVisibility: .visible
        ) {
            Button("运行维护任务", role: .destructive) {
                controller.runAll()
                confirming = false
            }
            Button("取消", role: .cancel) {
                confirming = false
            }
        } message: {
            Text("会重建固定缓存（移到废纸篓）、刷新界面进程并只读检查数据库；不删除个人文档，部分任务可能需要退出相关应用。")
        }
    }
}

private struct MaintenanceTaskCenterContent: View {
    let preview: Bool
    let report: MaintenanceReport.Report?
    let isRunning: Bool
    let onRun: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("维护任务与结果报告").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                if isRunning { ProgressView().controlSize(.small) }
                Button("运行维护任务", action: onRun)
                    .disabled(preview || isRunning)
                    .accessibilityIdentifier("maintenance.taskCenter.run")
            }
            Text("按快速查看与内存、搜索、数据库、系统维护四组汇总真实维护任务结果；区分完成、跳过、不需要与失败，不展示命令输出或私人内容。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let report {
                let totals = report.totals
                Text("完成 \(totals.completed) · 跳过 \(totals.skipped) · 不需要 \(totals.notNeeded) · 失败 \(totals.failed)")
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                    .accessibilityIdentifier("maintenance.taskCenter.totals")
                ForEach(report.groups) { summary in
                    groupView(summary, report: report)
                }
            } else {
                Text(preview ? "预览不执行维护任务。" : "尚未运行。点击「运行维护任务」执行固定任务集合。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary))
        .accessibilityIdentifier("maintenance.taskCenter.section")
    }

    private func groupView(_ summary: MaintenanceReport.GroupSummary, report: MaintenanceReport.Report) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(summary.group.title).font(.callout.weight(.semibold))
                Spacer(minLength: 8)
                Text("\(summary.total) 项")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            let results = report.results(in: summary.group)
            if results.isEmpty {
                Text("暂无任务结果。").font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(results) { result in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(result.outcome.title)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(outcomeColor(result.outcome))
                            .frame(width: 42, alignment: .leading)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(result.title).font(.caption)
                            if let detail = result.detail, !detail.isEmpty {
                                Text(detail)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
    }

    private func outcomeColor(_ outcome: MaintenanceReport.Outcome) -> Color {
        switch outcome {
        case .completed: return .green
        case .skipped: return .secondary
        case .notNeeded: return .secondary
        case .failed: return .orange
        }
    }
}
