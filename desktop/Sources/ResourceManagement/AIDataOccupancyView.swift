import ResourceCore
import SwiftUI

// F016 · 运行中数据保护（只读切片）。
// 预览模式只渲染内置确定性样例，不读取本机目录或进程；实时模式只有点击按钮后
// 才在后台任务中只读检查，主线程回写结果，不会自动扫描，也不会退出或修改任何进程。

struct AIDataOccupancyView: View {
    let preview: Bool

    @State private var report: AIDataOccupancyAudit.Report?
    @State private var busy = false
    @State private var notice: String?
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()

    private static let foundNote = "本次在当前用户可见进程中检测到打开项"

    static let sampleReport = AIDataOccupancyAudit.Report(
        targets: [
            AIDataOccupancyAudit.Target(
                id: ".claude/projects",
                tool: "Claude Code",
                path: ".claude/projects",
                status: .inUse("目录被打开")
            ),
            AIDataOccupancyAudit.Target(
                id: ".claude/worktrees",
                tool: "Claude Code",
                path: ".claude/worktrees",
                status: .notObserved
            ),
            AIDataOccupancyAudit.Target(
                id: ".codex/sessions",
                tool: "Codex",
                path: ".codex/sessions",
                status: .unknown("检查超时")
            ),
            AIDataOccupancyAudit.Target(
                id: ".codex/worktrees",
                tool: "Codex",
                path: ".codex/worktrees",
                status: .pathMissing
            ),
            AIDataOccupancyAudit.Target(
                id: ".codex/archived_sessions",
                tool: "Codex",
                path: ".codex/archived_sessions",
                status: .notObserved
            ),
            AIDataOccupancyAudit.Target(
                id: "Library/Application Support/Cursor/User/workspaceStorage",
                tool: "Cursor",
                path: "Library/Application Support/Cursor/User/workspaceStorage",
                status: .unknown("工具、权限或返回结果不可用")
            )
        ],
        incomplete: ["示例限制：1 个固定数据目录无法核验"],
        checkedAt: Date(timeIntervalSince1970: 1_716_000_000)
    )

    init(preview: Bool) {
        self.preview = preview
    }

    internal var shownReport: AIDataOccupancyAudit.Report? {
        preview ? Self.sampleReport : report
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("运行中数据保护").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                if busy && !preview {
                    Button("取消") { stop() }
                        .accessibilityIdentifier("ai.occupancy.cancel")
                }
            }
            Text("只读检查固定 AI 数据目录是否被当前用户可见进程打开。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("仅检查本次可见的当前用户进程打开项；未观察到不等于可安全清理；无法核验/超时的项保留；本版不识别具体进程、不退出程序、不删除数据。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("ai.occupancy.disclaimer")
            if preview {
                Text("预览样例：不读取本机目录或进程。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button("检查运行中占用") { startCheck() }
                    .disabled(preview || busy)
                    .accessibilityIdentifier("ai.occupancy.scan")
                if busy && !preview {
                    ProgressView().controlSize(.small)
                }
            }
            if let notice {
                Text(notice).font(.callout).foregroundStyle(.secondary)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onDisappear { stop(announce: false) }
    }

    @ViewBuilder
    private var content: some View {
        if busy && !preview {
            Text("正在检查当前用户可见进程的打开项…")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else if let shownReport {
            reportView(shownReport)
        } else {
            message("尚未检查。点击「检查运行中占用」查看固定 AI 数据目录的占用情况。")
        }
    }

    private func reportView(_ report: AIDataOccupancyAudit.Report) -> some View {
        let inUseCount = report.targets.filter { target in
            if case .inUse = target.status { return true }
            return false
        }.count
        let unknownCount = report.targets.filter { target in
            if case .unknown = target.status { return true }
            return false
        }.count

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 18) {
                summaryItem("检测到占用的工具/目录数", "\(inUseCount) 个")
                summaryItem("无法核验数", "\(unknownCount) 个")
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("ai.occupancy.summary")
            Text("检查时间：\(report.checkedAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption)
                .foregroundStyle(.secondary)
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(report.targets) { target in
                    targetRow(target)
                }
            }
            if !report.incomplete.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("检查不完整").font(.caption.weight(.semibold))
                    ForEach(report.incomplete, id: \.self) { note in
                        Text("· \(note)").font(.caption)
                    }
                }
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("ai.occupancy.incomplete")
            }
        }
    }

    private func targetRow(_ target: AIDataOccupancyAudit.Target) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(target.tool).font(.callout.weight(.medium))
                Spacer(minLength: 12)
                Text(statusText(target.status))
                    .font(.caption)
                    .foregroundStyle(statusColor(target.status))
                    .multilineTextAlignment(.trailing)
            }
            Text(target.path)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }

    private func summaryItem(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout.weight(.medium)).monospacedDigit()
        }
    }

    private func statusText(_ status: AIDataOccupancyAudit.Status) -> String {
        switch status {
        case .inUse(let note):
            if let note, !note.isEmpty, note != Self.foundNote {
                return "检测到占用（当前用户可见进程）：\(note)"
            }
            return "检测到占用（当前用户可见进程）"
        case .notObserved:
            return "未观察到打开项"
        case .unknown(let reason):
            return reason.isEmpty ? "无法核验" : "无法核验：\(reason)"
        case .pathMissing:
            return "未发现该数据目录"
        }
    }

    private func statusColor(_ status: AIDataOccupancyAudit.Status) -> Color {
        switch status {
        case .inUse, .unknown:
            return .orange
        case .notObserved, .pathMissing:
            return .secondary
        }
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
    }

    private func startCheck() {
        guard !preview, !busy else { return }
        let ticket = UUID()
        generation = ticket
        busy = true
        notice = nil
        job = Task { @MainActor in
            let worker = Task.detached(priority: .utility) {
                await AIDataOccupancyAudit.local()
            }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard generation == ticket, !Task.isCancelled else { return }
            report = result
            busy = false
            notice = nil
            job = nil
        }
    }

    private func stop(announce: Bool = true) {
        guard busy || job != nil else { return }
        generation = UUID()
        job?.cancel()
        job = nil
        busy = false
        if announce { notice = "已取消检查，未更新结果。" }
    }
}
