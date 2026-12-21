import ResourceCore
import SwiftUI

/// F142 / F144 · 系统维护只读检查页。
///
/// 固定公共签名：`MaintenanceAuditPage(preview:)`。
/// - `preview == true`：只渲染内置确定性样例，显示「预览样例」标注；不读取
///   宿主任何目录，按钮禁用。
/// - `preview == false`：进入页面不自动扫描；用户点击各区块按钮后才在后台
///   只读检查，主线程回写结果。两个区块各自维护任务与代次，旧任务结果不会
///   覆盖新一轮检查；页面离开时取消并清理状态。所有检查都不修改系统。
struct MaintenanceAuditPage: View {
    let preview: Bool

    @State private var launchdReport: LaunchdProgramAudit.Report?
    @State private var launchdBusy = false
    @State private var launchdJob: Task<Void, Never>?
    @State private var launchdGeneration = UUID()

    @State private var savedReport: SavedWindowStateAudit.Report?
    @State private var savedBusy = false
    @State private var savedJob: Task<Void, Never>?
    @State private var savedGeneration = UUID()

    init(preview: Bool) {
        self.preview = preview
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                MaintenanceTaskCenterView(preview: preview)
                Divider()
                OperationQueueView(preview: preview)
                Divider()
                DiskPermissionRepairView(preview: preview)
                Divider()
                PeriodicMaintenanceView(preview: preview)
                Divider()
                launchdSection
                Divider()
                BrokenLoginItemCleanupView(preview: preview)
                Divider()
                savedStateSection
                Divider()
                QuarantineHistoryView(preview: preview)
                Divider()
                SpotlightRuleAuditView(preview: preview)
                Divider()
                BrokenPreferenceAuditView(preview: preview)
                Divider()
                SharedFileListAuditView(preview: preview)
                Divider()
                LegacyOverridesView(preview: preview)
                Divider()
                MountedDiskImagesView(preview: preview)
                Divider()
                QuickLookCacheView(preview: preview)
                Divider()
                OpenWithRegistrationView(preview: preview)
                Divider()
                NotificationHistoryView(preview: preview)
                Divider()
                DatabaseVacuumView(preview: preview)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onDisappear {
            cancelLaunchd()
            cancelSaved()
        }
    }

    /// 预览只展示合成样例；生产态在点击检查前保持空。
    internal var shownLaunchdReport: LaunchdProgramAudit.Report? {
        launchdReport ?? (preview ? Self.sampleLaunchdReport : nil)
    }

    internal var shownSavedWindowStateReport: SavedWindowStateAudit.Report? {
        savedReport ?? (preview ? Self.sampleSavedWindowStateReport : nil)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("系统维护只读检查").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
            }
            Text("以下区块只读取本机配置与文件元数据，不修改系统、不删除文件，也不启动或停止任何服务。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - F142 失效后台服务

    private var launchdSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("失效后台服务（只读）").font(.headline)
                Spacer(minLength: 12)
                if launchdBusy {
                    ProgressView().controlSize(.small)
                    Button("取消检查", action: cancelLaunchd)
                }
                Button("检查失效后台服务", action: startLaunchdAudit)
                    .disabled(preview || launchdBusy)
                    .accessibilityIdentifier("maintenance.launchd.scan")
            }
            Text("仅静态读取 launchd plist 中的程序路径；不调用 launchctl，不启动/停止/删除服务，不读取环境变量或其他参数。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let report = shownLaunchdReport {
                launchdReportView(report)
            } else if launchdBusy {
                ProgressView("正在只读检查后台服务配置…").controlSize(.small)
            } else {
                Text(preview ? "预览不读取本机 plist。" : "尚未检查。点击上方按钮开始只读检查。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func launchdReportView(_ report: LaunchdProgramAudit.Report) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 18) {
                summaryItem("已检查配置", "\(report.checked) 项")
                summaryItem("待复核", "\(report.findings.count) 项")
                summaryItem("无法核验", "\(report.skippedUnverifiable) 项")
                if report.malformed > 0 {
                    summaryItem("格式异常", "\(report.malformed) 项")
                }
                if report.unreadable > 0 {
                    summaryItem("无法读取", "\(report.unreadable) 项")
                }
            }
            if report.findings.isEmpty {
                Text("已检查范围内未发现指向缺失程序的配置。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(report.findings) { finding in
                        launchdFindingRow(finding)
                    }
                }
            }
            if !report.incomplete.isEmpty {
                Text("未完整核验：\(report.incomplete.joined(separator: "；"))")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if !report.checkedSources.isEmpty {
                Text("已检查来源：\(report.checkedSources.joined(separator: "、"))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
    }

    private func launchdFindingRow(_ finding: LaunchdProgramAudit.Finding) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(finding.label ?? "（未提供 Label）")
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(finding.domain.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("配置文件：\(finding.fileName)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("缺失程序：\(finding.programPath)")
                .font(.caption)
                .foregroundStyle(.orange)
                .textSelection(.enabled)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - F144 30 天前的窗口状态

    private var savedStateSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("30 天前的窗口状态（只读）").font(.headline)
                Spacer(minLength: 12)
                if savedBusy {
                    ProgressView().controlSize(.small)
                    Button("取消检查", action: cancelSaved)
                }
                Button("检查旧窗口状态", action: startSavedAudit)
                    .disabled(preview || savedBusy)
                    .accessibilityIdentifier("maintenance.savedState.scan")
            }
            Text("仅列出超过 30 天的 Saved Application State 候选，不清理、不删除，关闭相关应用后再处理。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let report = shownSavedWindowStateReport {
                savedReportView(report)
            } else if savedBusy {
                ProgressView("正在只读检查窗口状态目录…").controlSize(.small)
            } else {
                Text(preview ? "预览不读取本机窗口状态目录。" : "尚未检查。点击上方按钮开始只读检查。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func savedReportView(_ report: SavedWindowStateAudit.Report) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 18) {
                summaryItem("已检查目录", "\(report.scanned) 个")
                summaryItem("待复核候选", "\(report.candidates.count) 个")
            }
            if report.rootMissing {
                Text("未找到 Saved Application State 目录，或该路径不是目录。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if report.candidates.isEmpty {
                Text("在已检查范围内未发现超过 30 天的旧窗口状态目录。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(report.candidates) { candidate in
                        savedCandidateRow(candidate)
                    }
                }
            }
            if !report.incomplete.isEmpty {
                Text("未完整核验：\(report.incomplete.joined(separator: "；"))")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
    }

    private func savedCandidateRow(_ candidate: SavedWindowStateAudit.Candidate) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(candidate.id)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .textSelection(.enabled)
                Spacer(minLength: 8)
                Text(savedSizeDescription(candidate))
                    .font(.caption)
                    .foregroundStyle(candidate.isPartial ? Color.orange : Color.secondary)
            }
            Text("最后修改：\(savedDateDescription(candidate.lastModified))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    private func summaryItem(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout.weight(.medium))
        }
    }

    private func savedSizeDescription(_ candidate: SavedWindowStateAudit.Candidate) -> String {
        guard let bytes = candidate.logicalBytes else { return "大小未能测量（部分）" }
        let measured = DashboardFormat.bytes(bytes)
        return candidate.isPartial ? "至少 \(measured)（部分）" : measured
    }

    private func savedDateDescription(_ date: Date?) -> String {
        guard let date else { return "时间未知" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    // MARK: - 后台检查编排（预览禁用；点击后才启动）

    private func startLaunchdAudit() {
        guard !preview, !launchdBusy else { return }
        let ticket = launchdGeneration
        launchdReport = nil
        launchdBusy = true
        launchdJob = Task { @MainActor in
            let result = await Task.detached(priority: .utility) {
                LaunchdProgramAudit.local()
            }.value
            guard !Task.isCancelled, launchdGeneration == ticket else { return }
            launchdReport = result
            launchdBusy = false
            launchdJob = nil
        }
    }

    private func cancelLaunchd() {
        launchdGeneration = UUID()
        launchdJob?.cancel()
        launchdJob = nil
        launchdBusy = false
    }

    private func startSavedAudit() {
        guard !preview, !savedBusy else { return }
        let ticket = savedGeneration
        savedReport = nil
        savedBusy = true
        savedJob = Task { @MainActor in
            let result = await Task.detached(priority: .utility) {
                SavedWindowStateAudit.local()
            }.value
            guard !Task.isCancelled, savedGeneration == ticket else { return }
            savedReport = result
            savedBusy = false
            savedJob = nil
        }
    }

    private func cancelSaved() {
        savedGeneration = UUID()
        savedJob?.cancel()
        savedJob = nil
        savedBusy = false
    }
}

// MARK: - 离屏预览确定性样例（仅 preview == true 使用）

extension MaintenanceAuditPage {
    internal static var sampleLaunchdReport: LaunchdProgramAudit.Report {
        LaunchdProgramAudit.Report(
            findings: [
                LaunchdProgramAudit.Finding(
                    id: "/示例用户/Library/LaunchAgents/dev.example.preview.helper.plist",
                    domain: .userAgent,
                    label: "dev.example.preview.helper",
                    fileName: "dev.example.preview.helper.plist",
                    programPath: "/示例应用/PreviewHelper.app/Contents/MacOS/PreviewHelper"
                ),
                LaunchdProgramAudit.Finding(
                    id: "/示例本机/Library/LaunchDaemons/dev.example.preview.daemon.plist",
                    domain: .localDaemon,
                    label: "dev.example.preview.daemon",
                    fileName: "dev.example.preview.daemon.plist",
                    programPath: "/示例应用/PreviewDaemon.app/Contents/MacOS/PreviewDaemon"
                )
            ],
            checked: 4,
            skippedUnverifiable: 1,
            malformed: 1,
            unreadable: 0,
            incomplete: ["示例限制：已跳过 1 个符号链接"],
            checkedSources: [
                "/示例用户/Library/LaunchAgents",
                "/示例本机/Library/LaunchAgents",
                "/示例本机/Library/LaunchDaemons"
            ]
        )
    }

    internal static var sampleSavedWindowStateReport: SavedWindowStateAudit.Report {
        let base = Date(timeIntervalSinceReferenceDate: 0)
        return SavedWindowStateAudit.Report(
            candidates: [
                SavedWindowStateAudit.Candidate(
                    id: "dev.example.preview.editor",
                    logicalBytes: 1_048_576,
                    lastModified: base.addingTimeInterval(-62 * 86_400),
                    isPartial: false
                ),
                SavedWindowStateAudit.Candidate(
                    id: "dev.example.preview.notes",
                    logicalBytes: 2_560,
                    lastModified: base.addingTimeInterval(-45 * 86_400),
                    isPartial: true
                ),
                SavedWindowStateAudit.Candidate(
                    id: "dev.example.preview.terminal",
                    logicalBytes: 0,
                    lastModified: base.addingTimeInterval(-31 * 86_400),
                    isPartial: false
                )
            ],
            scanned: 7,
            incomplete: ["示例限制：1 个候选目录含未跟随的符号链接，大小为已测下界"],
            rootMissing: false
        )
    }
}
