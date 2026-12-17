import ResourceCore
import SwiftUI

/// F017 / F137 / F138 · AI worktree 只读保留判定视图。
///
/// - 预览模式只渲染固定合成样例，不读取宿主目录、不运行 git，按钮禁用。
/// - 实时模式进入页面不自动检查；点击「检查 AI worktree」后才在后台任务中
///   调用 `AIWorktreeAudit.local(idleDays:now:)`，主线程回写结果；代次与任务
///   取消防止旧结果覆盖新检查；离开页面时取消并清理。
/// - 本版只读：只显示保留判定、闲置候选与已完成候选，不移动、不删除任何 worktree，
///   分支和提交始终保留。
struct AIWorktreeView: View {
    let preview: Bool

    @State private var idleDays = 30
    @State private var report: AIWorktreeAudit.Report?
    @State private var loading = false
    @State private var notice: String?
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()

    static let idleDayOptions = [7, 30, 90, 180, 365]
    static let sampleNow = Date(timeIntervalSince1970: 1_760_000_000)

    init(preview: Bool) {
        self.preview = preview
    }

    internal var shownReport: AIWorktreeAudit.Report? {
        preview ? Self.sampleReport : report
    }

    private var selectedIdleDays: Int {
        preview ? Self.sampleReport.idleDays : idleDays
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("AI worktree 保留判定").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                if loading && !preview {
                    Button("取消") { stop() }
                        .accessibilityIdentifier("ai.worktree.cancel")
                }
            }
            Text("只读检查 worktree 的未提交改动、仅本地文件、独有提交、锁定、子模块配置、近期活动或未知状态；闲置不代表可以无损删除。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("仅扫描固定 home 容器 .claude/.codex/.t3 的 worktrees；项目内 .claude/worktrees 尚未接入；只读，不移动/删除工作树。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if preview {
                Text("预览样例：不读取本机目录，也不运行 git。")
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
            Picker("闲置阈值", selection: $idleDays) {
                ForEach(Self.idleDayOptions, id: \.self) { days in
                    Text("\(days) 天").tag(days)
                }
            }
            .pickerStyle(.menu)
            .fixedSize()
            .disabled(preview || loading)
            .accessibilityIdentifier("ai.worktree.days")
            Button("检查 AI worktree") { start() }
                .disabled(preview || loading)
                .accessibilityIdentifier("ai.worktree.scan")
            if loading && !preview {
                ProgressView().controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if loading && !preview {
            Text("正在只读检查 AI worktree…")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else if let shown = shownReport {
            reportView(shown)
        } else {
            Text("尚未检查。选择闲置阈值后点击「检查 AI worktree」。")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func reportView(_ report: AIWorktreeAudit.Report) -> some View {
        let idleCandidates = report.worktrees.filter { isIdle($0, in: report) }
        let completedCandidates = report.worktrees.filter(\.isCompletedCandidate)
        let unknownCount = report.worktrees.filter { worktree in
            if case .unknown = worktree.state { return true }
            return false
        }.count
        return VStack(alignment: .leading, spacing: 12) {
            summary(
                report: report,
                unknownCount: unknownCount,
                idleCount: idleCandidates.count,
                completedCount: completedCandidates.count
            )
            incompleteSection(report.incomplete)
            allWorktreesSection(report)
            idleSection(idleCandidates)
            completedSection(completedCandidates)
        }
    }

    private func summary(
        report: AIWorktreeAudit.Report,
        unknownCount: Int,
        idleCount: Int,
        completedCount: Int
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("已检查容器 \(report.containersChecked.count) 个 · 工作树 \(report.worktrees.count) 个 · 无法核验 \(unknownCount) 个 · 闲置候选 \(idleCount) 个（按 \(selectedIdleDays) 天） · 已完成候选 \(completedCount) 个")
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("ai.worktree.summary")
            if !report.containersChecked.isEmpty {
                Text("已检查容器：" + report.containersChecked.joined(separator: "、"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func incompleteSection(_ notes: [String]) -> some View {
        if !notes.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("检查不完整").font(.caption.weight(.semibold))
                ForEach(notes, id: \.self) { note in
                    Text("· \(note)").font(.caption)
                }
            }
            .foregroundStyle(.orange)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("ai.worktree.incomplete")
        }
    }

    private func allWorktreesSection(_ report: AIWorktreeAudit.Report) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("全部工作树（F017 保留判定）").font(.callout.weight(.semibold))
            Text("保留判定只陈述已核验事实；最近提交时间仅来自 Git 提交记录，不代表文件实时修改时间。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if report.worktrees.isEmpty {
                message("在已检查的固定容器中未发现 worktree 目录。")
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(report.worktrees) { worktree in
                        worktreeRow(worktree, isIdleCandidate: isIdle(worktree, in: report))
                    }
                }
            }
        }
        .accessibilityIdentifier("ai.worktree.all")
    }

    private func worktreeRow(
        _ worktree: AIWorktreeAudit.Worktree,
        isIdleCandidate: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(worktree.name).font(.callout.weight(.medium))
                Spacer(minLength: 12)
                stateBadge(worktree.state)
            }
            Text(worktree.path)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Text("未提交改动：\(yesNoUnknown(worktree.hasTrackedChanges)) · 仅本地文件：\(yesNoUnknown(worktree.hasLocalOnlyFiles)) · 独有提交：\(uniqueText(worktree.uniqueCommitCount)) · 锁定：\(worktree.isLocked ? "是" : "否") · 子模块配置：\(worktree.hasSubmoduleConfig ? "有" : "无")")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("最近提交：\(dateText(worktree.lastActivity)) · 链接工作树：\(worktree.isLinkedWorktree ? "是" : "否")")
                .font(.caption)
                .foregroundStyle(.secondary)
            if case .unknown(let reason) = worktree.state {
                Text("无法核验：\(reason)")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            retentionNotesView(worktree.retentionNotes)
            if isIdleCandidate || worktree.isCompletedCandidate {
                HStack(spacing: 8) {
                    if isIdleCandidate { tag("闲置候选", warning: true) }
                    if worktree.isCompletedCandidate { tag("已完成候选") }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("ai.worktree.row.\(worktree.id)")
    }

    private func retentionNotesView(_ notes: [String]) -> some View {
        Group {
            if notes.isEmpty {
                Text("保留理由：未发现额外保留理由")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("保留理由：" + notes.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func idleSection(_ candidates: [AIWorktreeAudit.Worktree]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("闲置候选（F137）").font(.callout.weight(.semibold))
            Text("按所选 \(selectedIdleDays) 天保留期筛选已核验 worktree；分支和提交保留，有未提交改动或仅本地文件时保留理由必须保留；本版只读，不移动未提交改动、不删除工作树。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if candidates.isEmpty {
                message("没有超过所选保留期的已核验候选")
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(candidates) { worktree in
                        candidateRow(
                            worktree,
                            note: "超过所选 \(selectedIdleDays) 天无提交活动；分支和提交保留"
                        )
                    }
                }
            }
        }
        .accessibilityIdentifier("ai.worktree.idle")
    }

    private func completedSection(_ candidates: [AIWorktreeAudit.Worktree]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("已完成候选（F138）").font(.callout.weight(.semibold))
            Text("干净且未发现独有提交/锁定/子模块配置；本版只读，不删除工作目录，分支和提交保留。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if candidates.isEmpty {
                message("没有已核验的已完成候选")
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(candidates) { worktree in
                        candidateRow(
                            worktree,
                            note: "干净且无独有提交/锁定/子模块配置；分支和提交保留，本版不删除"
                        )
                    }
                }
            }
        }
        .accessibilityIdentifier("ai.worktree.completed")
    }

    private func candidateRow(
        _ worktree: AIWorktreeAudit.Worktree,
        note: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(worktree.name).font(.callout.weight(.medium))
            Text(worktree.path)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Text("最近提交：\(dateText(worktree.lastActivity)) · \(note)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !worktree.retentionNotes.isEmpty {
                Text("保留理由：" + worktree.retentionNotes.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .combine)
    }

    private func isIdle(
        _ worktree: AIWorktreeAudit.Worktree,
        in report: AIWorktreeAudit.Report
    ) -> Bool {
        guard worktree.state == .ready, let lastActivity = worktree.lastActivity else {
            return false
        }
        return report.checkedAt.timeIntervalSince(lastActivity)
            > Double(max(0, selectedIdleDays)) * 86_400
    }

    private func stateBadge(_ state: AIWorktreeAudit.State) -> some View {
        switch state {
        case .ready:
            return badge("已核验")
        case .unknown:
            return badge("无法核验", warning: true)
        }
    }

    private func badge(_ text: String, warning: Bool = false) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(warning ? Color.orange : Color.secondary)
    }

    private func tag(_ text: String, warning: Bool = false) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(warning ? Color.orange : Color.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().strokeBorder((warning ? Color.orange : Color.secondary).opacity(0.35)))
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
    }

    private func yesNoUnknown(_ value: Bool?) -> String {
        guard let value else { return "未知" }
        return value ? "是" : "否"
    }

    private func uniqueText(_ count: Int?) -> String {
        guard let count else { return "未知" }
        return "\(count)"
    }

    private func dateText(_ date: Date?) -> String {
        guard let date else { return "未知" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    // MARK: - Background check orchestration

    private func start() {
        guard !preview, !loading, job == nil else { return }
        let ticket = UUID()
        generation = ticket
        let days = idleDays
        let now = Date()
        report = nil
        notice = nil
        loading = true
        job = Task { @MainActor in
            defer {
                if generation == ticket {
                    loading = false
                    job = nil
                }
            }
            let worker = Task.detached(priority: .utility) {
                await AIWorktreeAudit.local(idleDays: days, now: now)
            }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard generation == ticket, !Task.isCancelled else { return }
            report = result
        }
    }

    private func stop(announce: Bool = true) {
        guard loading || job != nil else { return }
        generation = UUID()
        job?.cancel()
        job = nil
        loading = false
        if announce { notice = "已取消检查，未更新结果。" }
    }

    // MARK: - Deterministic preview sample

    static let sampleReport: AIWorktreeAudit.Report = {
        let now = sampleNow
        let day: TimeInterval = 86_400
        func worktree(
            container: String,
            name: String,
            isLinked: Bool = true,
            isLocked: Bool = false,
            hasSubmodules: Bool = false,
            tracked: Bool?,
            local: Bool?,
            unique: Int?,
            lastActivity: Date?,
            state: AIWorktreeAudit.State,
            notes: [String],
            idle: Bool,
            completed: Bool
        ) -> AIWorktreeAudit.Worktree {
            let path = container + "/" + name
            return AIWorktreeAudit.Worktree(
                id: path,
                container: container,
                name: name,
                path: path,
                isLinkedWorktree: isLinked,
                isLocked: isLocked,
                hasSubmoduleConfig: hasSubmodules,
                hasTrackedChanges: tracked,
                hasLocalOnlyFiles: local,
                uniqueCommitCount: unique,
                lastActivity: lastActivity,
                state: state,
                retentionNotes: notes,
                isIdleCandidate: idle,
                isCompletedCandidate: completed
            )
        }
        return AIWorktreeAudit.Report(
            worktrees: [
                worktree(
                    container: ".claude/worktrees",
                    name: "done-feature",
                    tracked: false,
                    local: false,
                    unique: 0,
                    lastActivity: now.addingTimeInterval(-10 * day),
                    state: .ready,
                    notes: ["近期有提交活动"],
                    idle: false,
                    completed: true
                ),
                worktree(
                    container: ".claude/worktrees",
                    name: "feature-checkout-dirty",
                    tracked: true,
                    local: false,
                    unique: 2,
                    lastActivity: now.addingTimeInterval(-40 * day),
                    state: .ready,
                    notes: ["有已跟踪文件的未提交改动", "有 2 个独有提交"],
                    idle: true,
                    completed: false
                ),
                worktree(
                    container: ".claude/worktrees",
                    name: "submodule-cleanup",
                    hasSubmodules: true,
                    tracked: false,
                    local: false,
                    unique: 0,
                    lastActivity: now.addingTimeInterval(-50 * day),
                    state: .ready,
                    notes: ["发现子模块配置，未展开校验"],
                    idle: true,
                    completed: false
                ),
                worktree(
                    container: ".claude/worktrees",
                    name: "unverifiable",
                    tracked: nil,
                    local: nil,
                    unique: nil,
                    lastActivity: nil,
                    state: .unknown("无法核验 Git 状态"),
                    notes: ["存在无法核验项，保留不判候选"],
                    idle: false,
                    completed: false
                ),
                worktree(
                    container: ".codex/worktrees",
                    name: "experiment-notes",
                    tracked: false,
                    local: true,
                    unique: 0,
                    lastActivity: now.addingTimeInterval(-45 * day),
                    state: .ready,
                    notes: ["有仅本地文件（未跟踪）"],
                    idle: true,
                    completed: false
                ),
                worktree(
                    container: ".codex/worktrees",
                    name: "plain-folder",
                    isLinked: false,
                    tracked: nil,
                    local: nil,
                    unique: nil,
                    lastActivity: nil,
                    state: .unknown("未发现 Git 元数据"),
                    notes: ["存在无法核验项，保留不判候选"],
                    idle: false,
                    completed: false
                ),
                worktree(
                    container: ".codex/worktrees",
                    name: "topic-feature",
                    tracked: false,
                    local: false,
                    unique: 3,
                    lastActivity: now.addingTimeInterval(-5 * day),
                    state: .ready,
                    notes: ["有 3 个独有提交", "近期有提交活动"],
                    idle: false,
                    completed: false
                ),
                worktree(
                    container: ".t3/worktrees",
                    name: "locked-session",
                    isLocked: true,
                    tracked: false,
                    local: false,
                    unique: 0,
                    lastActivity: now.addingTimeInterval(-60 * day),
                    state: .ready,
                    notes: ["工作树已锁定"],
                    idle: true,
                    completed: false
                )
            ],
            containersChecked: [".claude/worktrees", ".codex/worktrees", ".t3/worktrees"],
            incomplete: [".claude/worktrees/legacy-link：符号链接，未跟随"],
            checkedAt: now,
            idleDays: 30
        )
    }()
}
