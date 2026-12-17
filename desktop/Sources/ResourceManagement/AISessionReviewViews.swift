import ResourceCore
import SwiftUI

// F015 / F136 · 独立可嵌入的只读会话审查视图。
// 预览模式只渲染内置确定性样例，不读取本机目录；实时模式只有点击按钮后才在
// 后台任务中扫描，主线程更新结果，且不会自动扫描。

struct AISessionRetentionView: View {
    let preview: Bool
    @State private var retentionDays = 30
    @State private var report: AISessionReview.RetentionReport?
    @State private var busy = false
    @State private var notice: String?
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()

    static let retentionOptions = [7, 30, 90, 180, 365]

    static let sampleReport = AISessionReview.RetentionReport(
        retentionDays: 30,
        scannedCount: 4,
        scannedBytes: 640_000,
        candidates: [
            AISessionReview.SessionRecord(
                id: "sample-claude",
                tool: "Claude Code",
                source: ".claude/projects",
                lastModified: Date(timeIntervalSince1970: 1_710_000_000),
                logicalBytes: 128_000
            ),
            AISessionReview.SessionRecord(
                id: "sample-codex",
                tool: "Codex",
                source: ".codex/sessions",
                lastModified: Date(timeIntervalSince1970: 1_700_000_000),
                logicalBytes: 48_000
            )
        ],
        candidateBytes: 176_000,
        incomplete: []
    )

    init(preview: Bool) {
        self.preview = preview
    }

    private var shownReport: AISessionReview.RetentionReport? {
        preview ? Self.sampleReport : report
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("按保留期列出会话").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                if busy && !preview {
                    Button("取消") { stop() }
                        .accessibilityIdentifier("ai.retention.cancel")
                }
            }
            Text("只列出固定会话目录中超过所选保留期未更新的会话元数据；不读取对话正文，不删除文件。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if preview {
                Text("预览样例：不读取本机会话目录。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            controls
            if let notice {
                Text(notice).font(.callout).foregroundStyle(.secondary)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onDisappear { stop(announce: false) }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Picker("保留期", selection: $retentionDays) {
                ForEach(Self.retentionOptions, id: \.self) { days in
                    Text("\(days) 天").tag(days)
                }
            }
            .pickerStyle(.menu)
            .fixedSize()
            .disabled(preview || busy)
            .accessibilityIdentifier("ai.retention.days")
            Button("按保留期列出会话") { startScan() }
                .disabled(preview || busy)
                .accessibilityIdentifier("ai.retention.scan")
            if busy && !preview {
                ProgressView().controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if busy && !preview {
            Text("正在读取会话元数据…").font(.callout).foregroundStyle(.secondary)
        } else if let shownReport {
            summary(shownReport)
            incompleteSection(shownReport.incomplete)
            if shownReport.candidates.isEmpty {
                emptyMessage(shownReport)
            } else {
                candidateList(shownReport)
            }
        } else {
            message("尚未扫描。选择保留期后点击「按保留期列出会话」。")
        }
    }

    private func summary(_ report: AISessionReview.RetentionReport) -> some View {
        Text("扫描会话 \(report.scannedCount) 个 · 候选 \(report.candidates.count) 个 · 候选逻辑大小 \(DashboardFormat.bytes(report.candidateBytes))")
            .font(.callout.weight(.medium))
            .monospacedDigit()
            .accessibilityIdentifier("ai.retention.summary")
    }

    private func emptyMessage(_ report: AISessionReview.RetentionReport) -> some View {
        let text: String
        if report.scannedCount == 0 && !report.incomplete.isEmpty {
            text = "未能读取会话元数据，请查看上方说明。"
        } else if !report.incomplete.isEmpty {
            text = "在已读取的会话中，没有超过 \(report.retentionDays) 天未更新的会话。"
        } else {
            text = "没有超过 \(report.retentionDays) 天未更新的会话。"
        }
        return message(text)
    }

    @ViewBuilder
    private func incompleteSection(_ notes: [String]) -> some View {
        if !notes.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("读取不完整").font(.caption.weight(.semibold))
                ForEach(notes, id: \.self) { note in
                    Text("· \(note)").font(.caption)
                }
            }
            .foregroundStyle(.orange)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("ai.retention.incomplete")
        }
    }

    private func candidateList(_ report: AISessionReview.RetentionReport) -> some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(report.candidates) { record in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(record.tool).font(.callout.weight(.medium))
                        Spacer(minLength: 12)
                        Text(sessionSizeText(record.logicalBytes))
                            .font(.caption)
                            .monospacedDigit()
                    }
                    Text("最近活动：\(sessionActivityText(record.lastModified))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("早于 \(report.retentionDays) 天未更新")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
    }

    private func startScan() {
        guard !preview, !busy else { return }
        let ticket = UUID()
        generation = ticket
        let days = retentionDays
        let now = Date()
        busy = true
        notice = nil
        job = Task { @MainActor in
            let worker = Task.detached(priority: .utility) {
                AISessionReview.localRetention(days: days, now: now)
            }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard generation == ticket, !Task.isCancelled else { return }
            report = result
            busy = false
            job = nil
        }
    }

    private func stop(announce: Bool = true) {
        guard busy || job != nil else { return }
        generation = UUID()
        job?.cancel()
        job = nil
        busy = false
        if announce { notice = "已取消读取，未更新结果。" }
    }
}

struct AIMissingProjectsView: View {
    let preview: Bool
    @State private var report: AISessionReview.MissingProjectReport?
    @State private var busy = false
    @State private var notice: String?
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()

    static let sampleReport = AISessionReview.MissingProjectReport(
        missing: [
            AISessionReview.MissingProjectItem(
                id: "sample-missing-claude",
                tool: "Claude Code",
                projectPath: "/Users/example/Projects/旧项目示例",
                lastModified: Date(timeIntervalSince1970: 1_715_000_000),
                logicalBytes: 96_000
            ),
            AISessionReview.MissingProjectItem(
                id: "sample-missing-codex",
                tool: "Codex",
                projectPath: "/Volumes/Archive/Demo Project",
                lastModified: Date(timeIntervalSince1970: 1_705_000_000),
                logicalBytes: 32_000
            )
        ],
        checked: 6,
        unknown: 1,
        incomplete: []
    )

    init(preview: Bool) {
        self.preview = preview
    }

    private var shownReport: AISessionReview.MissingProjectReport? {
        preview ? Self.sampleReport : report
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("找不到项目文件夹的对话").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                if busy && !preview {
                    Button("取消") { stop() }
                        .accessibilityIdentifier("ai.missingProjects.cancel")
                }
            }
            Text("只读取会话前置元数据中的 cwd，不保存对话正文，不删除文件。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if preview {
                Text("预览样例：不读取本机会话目录。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button("检查找不到项目的对话") { startCheck() }
                    .disabled(preview || busy)
                    .accessibilityIdentifier("ai.missingProjects.scan")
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
            Text("正在检查会话前置元数据…").font(.callout).foregroundStyle(.secondary)
        } else if let shownReport {
            summary(shownReport)
            incompleteSection(shownReport.incomplete)
            if shownReport.missing.isEmpty {
                emptyMessage(shownReport)
            } else {
                missingList(shownReport.missing)
            }
        } else {
            message("尚未检查。点击「检查找不到项目的对话」读取会话前置元数据中的 cwd。")
        }
    }

    private func summary(_ report: AISessionReview.MissingProjectReport) -> some View {
        Text("已检查 \(report.checked) 个会话 · 未知 \(report.unknown) 个 · 找不到项目 \(report.missing.count) 个")
            .font(.callout.weight(.medium))
            .monospacedDigit()
            .accessibilityIdentifier("ai.missingProjects.summary")
    }

    private func emptyMessage(_ report: AISessionReview.MissingProjectReport) -> some View {
        let text: String
        if report.checked == 0 && report.unknown == 0 && !report.incomplete.isEmpty {
            text = "未能读取会话元数据，请查看上方说明。"
        } else if report.unknown > 0 {
            text = "没有发现找不到项目文件夹的对话；另有 \(report.unknown) 个会话无法判定（缺少可用 cwd 或项目路径无法核验）。"
        } else {
            text = "没有发现找不到项目文件夹的对话。"
        }
        return message(text)
    }

    @ViewBuilder
    private func incompleteSection(_ notes: [String]) -> some View {
        if !notes.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("读取不完整").font(.caption.weight(.semibold))
                ForEach(notes, id: \.self) { note in
                    Text("· \(note)").font(.caption)
                }
            }
            .foregroundStyle(.orange)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("ai.missingProjects.incomplete")
        }
    }

    private func missingList(_ items: [AISessionReview.MissingProjectItem]) -> some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(item.tool).font(.callout.weight(.medium))
                        Spacer(minLength: 12)
                        Text(sessionSizeText(item.logicalBytes))
                            .font(.caption)
                            .monospacedDigit()
                    }
                    Text("找不到的项目文件夹：\(item.projectPath)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Text("最近活动：\(sessionActivityText(item.lastModified))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityElement(children: .combine)
            }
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
                AISessionReview.localMissingProjects()
            }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard generation == ticket, !Task.isCancelled else { return }
            report = result
            busy = false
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

private func sessionSizeText(_ bytes: UInt64?) -> String {
    guard let bytes else { return "大小未知" }
    return DashboardFormat.bytes(bytes)
}

private func sessionActivityText(_ date: Date?) -> String {
    guard let date else { return "时间未知" }
    return date.formatted(date: .abbreviated, time: .shortened)
}
