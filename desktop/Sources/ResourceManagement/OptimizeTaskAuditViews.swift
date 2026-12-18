import ResourceCore
import SwiftUI

// F143 / F149 / F152 / F154 · 系统优化只读检查视图。
// 预览模式只显示内置合成样例，不读取宿主目录或数据库；实时模式进入页面不自动检查，
// 只有用户点击按钮后才在后台只读检查，主线程回写结果；离开页面取消并清理任务。

// MARK: - F143 下载隔离记录

struct QuarantineHistoryView: View {
    let preview: Bool

    @State private var report: QuarantineHistoryAudit.Report?
    @State private var loading = false
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var notice: String?

    init(preview: Bool) {
        self.preview = preview
    }

    static let sampleReport = QuarantineHistoryAudit.Report(state: .entries(3))

    internal var shownReport: QuarantineHistoryAudit.Report? {
        preview ? Self.sampleReport : report
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("下载隔离记录（只读）").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                if loading && !preview {
                    ProgressView().controlSize(.small)
                    Button("取消检查", action: { stop() })
                        .accessibilityIdentifier("optimize.quarantine.cancel")
                }
                Button("检查下载隔离记录", action: start)
                    .disabled(preview || loading)
                    .accessibilityIdentifier("optimize.quarantine.scan")
            }
            Text("仅以只读方式统计 Gatekeeper 下载隔离记录条数；不读取记录内容、不清空记录、不修改数据库，也不改变文件隔离标记。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("optimize.quarantine.notice")
            }
            if let report = shownReport {
                reportView(report)
            } else if loading && !preview {
                ProgressView("正在只读统计下载隔离记录…").controlSize(.small)
            } else {
                Text(preview ? "预览不读取本机隔离历史数据库。" : "尚未检查。点击「检查下载隔离记录」开始只读统计。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .onDisappear { stop(announce: false) }
    }

    private func reportView(_ report: QuarantineHistoryAudit.Report) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            switch report.state {
            case .databaseMissing:
                Text("未发现下载隔离历史数据库（视为没有记录；未创建或修改数据库）。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .empty:
                Text("数据库存在，隔离历史记录为 0 条。")
                    .font(.callout.weight(.medium))
                    .accessibilityIdentifier("optimize.quarantine.summary")
            case .entries(let count):
                Text("隔离历史记录：\(count) 条（仅统计条数，不清空）")
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                    .accessibilityIdentifier("optimize.quarantine.summary")
            case .unavailable(let reason):
                Text("无法核验：\(reason)")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("optimize.quarantine.summary")
            }
            Text("~/" + report.databasePath)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Text(QuarantineHistoryAudit.note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func start() {
        guard !preview, !loading, job == nil else { return }
        let ticket = UUID()
        generation = ticket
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
                await QuarantineHistoryAudit.local()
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
}

// MARK: - F149 Spotlight 遗留规则

struct SpotlightRuleAuditView: View {
    let preview: Bool

    @State private var report: SpotlightRuleAudit.Report?
    @State private var loading = false
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var notice: String?

    init(preview: Bool) {
        self.preview = preview
    }

    static let sampleReport = SpotlightRuleAudit.Report(
        available: true,
        reason: nil,
        candidateRules: ["dev.example.preview.gone"],
        checkedRules: 5,
        keptRules: 4,
        appScanIncomplete: false,
        incomplete: []
    )

    internal var shownReport: SpotlightRuleAudit.Report? {
        preview ? Self.sampleReport : report
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("Spotlight 遗留规则（只读）").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                if loading && !preview {
                    ProgressView().controlSize(.small)
                    Button("取消检查", action: { stop() })
                        .accessibilityIdentifier("optimize.spotlight.cancel")
                }
                Button("检查 Spotlight 规则", action: start)
                    .disabled(preview || loading)
                    .accessibilityIdentifier("optimize.spotlight.scan")
            }
            Text("只读解析 com.apple.Spotlight 的启用规则，保留系统/Apple 与内置开关，仅列出形状像应用且在固定应用目录中未发现安装证据的规则供复核；不改写偏好设置、不删除规则。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("optimize.spotlight.notice")
            }
            if let report = shownReport {
                reportView(report)
            } else if loading && !preview {
                ProgressView("正在只读检查 Spotlight 规则…").controlSize(.small)
            } else {
                Text(preview ? "预览不读取本机 Spotlight 偏好设置。" : "尚未检查。点击「检查 Spotlight 规则」开始只读检查。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .onDisappear { stop(announce: false) }
    }

    private func reportView(_ report: SpotlightRuleAudit.Report) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !report.available {
                Text("无法核验：\(report.reason ?? "未知原因")")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("optimize.spotlight.summary")
            } else {
                Text("规则 \(report.checkedRules) 条 · 保留 \(report.keptRules) 条 · 待确认候选 \(report.candidateRules.count) 条")
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                    .accessibilityIdentifier("optimize.spotlight.summary")
                if report.appScanIncomplete {
                    Text("应用目录扫描不完整：未发现安装证据的规则未列为候选，需重新检查。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if report.candidateRules.isEmpty {
                    Text(report.checkedRules == 0
                         ? "未发现 EnabledPreferenceRules 或规则列表为空。"
                         : "未发现形状像应用且缺少安装证据的规则。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(report.candidateRules, id: \.self) { rule in
                            Text("· \(rule)（未在固定应用目录发现安装证据，需确认）")
                                .font(.caption.monospaced())
                                .foregroundStyle(.orange)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                }
            }
            if !report.incomplete.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("检查不完整").font(.caption.weight(.semibold))
                    ForEach(report.incomplete, id: \.self) { item in
                        Text("· \(item)").font(.caption)
                    }
                }
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("optimize.spotlight.incomplete")
            }
            Text(SpotlightRuleAudit.note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func start() {
        guard !preview, !loading, job == nil else { return }
        let ticket = UUID()
        generation = ticket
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
                SpotlightRuleAudit.local()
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
}

// MARK: - F152 损坏偏好配置

struct BrokenPreferenceAuditView: View {
    let preview: Bool

    @State private var report: BrokenPreferenceAudit.Report?
    @State private var loading = false
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var notice: String?

    init(preview: Bool) {
        self.preview = preview
    }

    static let sampleReport = BrokenPreferenceAudit.Report(
        scanned: 12,
        candidates: [
            BrokenPreferenceAudit.Candidate(
                id: "Library/Preferences/dev.example.preview.broken.plist",
                path: "Library/Preferences/dev.example.preview.broken.plist",
                reason: "无法解析"
            )
        ],
        incomplete: ["跳过符号链接：Library/Preferences/dev.example.preview.link.plist"]
    )

    internal var shownReport: BrokenPreferenceAudit.Report? {
        preview ? Self.sampleReport : report
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("损坏偏好配置（只读）").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                if loading && !preview {
                    ProgressView().controlSize(.small)
                    Button("取消检查", action: { stop() })
                        .accessibilityIdentifier("optimize.brokenPrefs.cancel")
                }
                Button("检查损坏偏好配置", action: start)
                    .disabled(preview || loading)
                    .accessibilityIdentifier("optimize.brokenPrefs.scan")
            }
            Text("只读解析 Preferences 与 ByHost 下的第三方 .plist，跳过 Apple/系统偏好、符号链接与不可读文件；只列出无法解析的候选，不修复、不删除、不重置。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("optimize.brokenPrefs.notice")
            }
            if let report = shownReport {
                reportView(report)
            } else if loading && !preview {
                ProgressView("正在只读检查偏好配置…").controlSize(.small)
            } else {
                Text(preview ? "预览不读取本机偏好设置。" : "尚未检查。点击「检查损坏偏好配置」开始只读检查。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .onDisappear { stop(announce: false) }
    }

    private func reportView(_ report: BrokenPreferenceAudit.Report) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("已读取偏好文件 \(report.scanned) 个 · 待复核候选 \(report.candidates.count) 个")
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .accessibilityIdentifier("optimize.brokenPrefs.summary")
            if report.candidates.isEmpty {
                Text("在已检查范围内未发现无法解析的第三方偏好文件。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(report.candidates) { candidate in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("~/\(candidate.path)")
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(candidate.reason)
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
            if !report.incomplete.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("检查不完整").font(.caption.weight(.semibold))
                    ForEach(report.incomplete, id: \.self) { item in
                        Text("· \(item)").font(.caption)
                    }
                }
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("optimize.brokenPrefs.incomplete")
            }
            Text(BrokenPreferenceAudit.note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func start() {
        guard !preview, !loading, job == nil else { return }
        let ticket = UUID()
        generation = ticket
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
                BrokenPreferenceAudit.local()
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
}

// MARK: - F154 共享文件列表

struct SharedFileListAuditView: View {
    let preview: Bool

    @State private var report: SharedFileListAudit.Report?
    @State private var loading = false
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var notice: String?

    init(preview: Bool) {
        self.preview = preview
    }

    static let sampleReport = SharedFileListAudit.Report(
        scanned: 4,
        candidates: [
            SharedFileListAudit.Candidate(
                id: "Library/Application Support/com.apple.sharedfilelist/com.apple.preview.broken.sfl3",
                path: "Library/Application Support/com.apple.sharedfilelist/com.apple.preview.broken.sfl3",
                reason: "无法解析"
            )
        ],
        incomplete: []
    )

    internal var shownReport: SharedFileListAudit.Report? {
        preview ? Self.sampleReport : report
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("最近使用与边栏共享文件列表（只读）").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                if loading && !preview {
                    ProgressView().controlSize(.small)
                    Button("取消检查", action: { stop() })
                        .accessibilityIdentifier("optimize.sharedLists.cancel")
                }
                Button("检查共享文件列表", action: start)
                    .disabled(preview || loading)
                    .accessibilityIdentifier("optimize.sharedLists.scan")
            }
            Text("只读检查 .sfl2/.sfl3/.sfl4 共享文件列表（排除 ApplicationRecentDocuments 最近使用列表），无法解析的只列为候选；不删除、不重建、不修改任何列表。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("optimize.sharedLists.notice")
            }
            if let report = shownReport {
                reportView(report)
            } else if loading && !preview {
                ProgressView("正在只读检查共享文件列表…").controlSize(.small)
            } else {
                Text(preview ? "预览不读取本机共享文件列表。" : "尚未检查。点击「检查共享文件列表」开始只读检查。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .onDisappear { stop(announce: false) }
    }

    private func reportView(_ report: SharedFileListAudit.Report) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("已读取列表文件 \(report.scanned) 个 · 待复核候选 \(report.candidates.count) 个")
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .accessibilityIdentifier("optimize.sharedLists.summary")
            if report.candidates.isEmpty {
                Text("在已检查范围内未发现无法解析的共享文件列表。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(report.candidates) { candidate in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("~/\(candidate.path)")
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(candidate.reason)
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
            if !report.incomplete.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("检查不完整").font(.caption.weight(.semibold))
                    ForEach(report.incomplete, id: \.self) { item in
                        Text("· \(item)").font(.caption)
                    }
                }
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("optimize.sharedLists.incomplete")
            }
            Text(SharedFileListAudit.note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func start() {
        guard !preview, !loading, job == nil else { return }
        let ticket = UUID()
        generation = ticket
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
                SharedFileListAudit.local()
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
}
