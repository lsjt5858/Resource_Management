import ResourceCore
import SwiftUI

// F147 / F148 / F156 · 系统优化只读检查续作视图。
// 预览模式只显示内置合成样例；实时模式进入页面不自动检查，点击按钮后在后台只读执行，
// 离开页面取消并清理任务；全部区块不修改注册、不清空通知记录、不执行 VACUUM。

// MARK: - F147 打开方式失效注册

struct OpenWithRegistrationView: View {
    let preview: Bool

    @State private var report: OpenWithRegistrationAudit.Report?
    @State private var loading = false
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var notice: String?

    init(preview: Bool) {
        self.preview = preview
    }

    static let sampleReport = OpenWithRegistrationAudit.Report(
        available: true,
        reason: nil,
        candidates: [
            OpenWithRegistrationAudit.Candidate(
                id: "dev.example.preview.gone",
                bundleID: "dev.example.preview.gone",
                handlerKeys: ["public.shell-script", "demo"]
            )
        ],
        checkedHandlers: 7,
        keptHandlers: 4,
        appScanIncomplete: false,
        incomplete: []
    )

    internal var shownReport: OpenWithRegistrationAudit.Report? {
        preview ? Self.sampleReport : report
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("打开方式失效注册（只读）").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                if loading && !preview {
                    ProgressView().controlSize(.small)
                    Button("取消检查", action: { stop() })
                        .accessibilityIdentifier("optimize.openWith.cancel")
                }
                Button("检查打开方式注册", action: start)
                    .disabled(preview || loading)
                    .accessibilityIdentifier("optimize.openWith.scan")
            }
            Text("只读解析 LaunchServices 打开方式注册，仅列出形状像应用且在固定应用目录未发现安装证据的注册目标供复核；不修改打开方式、不卸载任何应用。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("optimize.openWith.notice")
            }
            if let report = shownReport {
                reportView(report)
            } else if loading && !preview {
                ProgressView("正在只读检查打开方式注册…").controlSize(.small)
            } else {
                Text(preview ? "预览不读取本机 LaunchServices 注册。" : "尚未检查。点击「检查打开方式注册」开始只读检查。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .onDisappear { stop(announce: false) }
    }

    private func reportView(_ report: OpenWithRegistrationAudit.Report) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !report.available {
                Text("无法核验：\(report.reason ?? "未知原因")")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("optimize.openWith.summary")
            } else {
                Text("已检查注册 \(report.checkedHandlers) 条 · 保留 \(report.keptHandlers) 条 · 待确认候选 \(report.candidates.count) 个")
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                    .accessibilityIdentifier("optimize.openWith.summary")
                if report.appScanIncomplete {
                    Text("应用目录扫描不完整：未发现安装证据的注册未列为候选，需重新检查。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if report.candidates.isEmpty {
                    Text(report.checkedHandlers == 0
                         ? "未发现 LSHandlers 注册记录。"
                         : "未发现指向缺失应用的打开方式注册候选。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(report.candidates) { candidate in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(candidate.bundleID)
                                    .font(.caption.monospaced().weight(.semibold))
                                    .textSelection(.enabled)
                                Text("关联：\(candidate.handlerKeys.joined(separator: "、"))")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text("未在固定应用目录发现安装证据（需确认）。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                            .accessibilityElement(children: .combine)
                        }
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
                .accessibilityIdentifier("optimize.openWith.incomplete")
            }
            Text(OpenWithRegistrationAudit.note)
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
                OpenWithRegistrationAudit.local()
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

// MARK: - F148 30 天前通知记录

struct NotificationHistoryView: View {
    let preview: Bool

    @State private var report: NotificationHistoryAudit.Report?
    @State private var loading = false
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var notice: String?

    init(preview: Bool) {
        self.preview = preview
    }

    static let sampleReport = NotificationHistoryAudit.Report(
        state: .available(
            databaseBytes: 68 * 1024 * 1024,
            oldRecordCount: 12,
            overSizeThreshold: true
        )
    )

    internal var shownReport: NotificationHistoryAudit.Report? {
        preview ? Self.sampleReport : report
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("30 天前通知记录（只读）").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                if loading && !preview {
                    ProgressView().controlSize(.small)
                    Button("取消检查", action: { stop() })
                        .accessibilityIdentifier("optimize.notifications.cancel")
                }
                Button("检查 30 天前通知记录", action: start)
                    .disabled(preview || loading)
                    .accessibilityIdentifier("optimize.notifications.scan")
            }
            Text("只读统计 Notification Center 数据库大小与 30 天前已送达记录条数；不读取通知内容、不删除记录、不 VACUUM、不重启通知中心。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("optimize.notifications.notice")
            }
            if let report = shownReport {
                reportView(report)
            } else if loading && !preview {
                ProgressView("正在只读统计通知记录…").controlSize(.small)
            } else {
                Text(preview ? "预览不读取本机通知数据库。" : "尚未检查。点击「检查 30 天前通知记录」开始只读统计。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .onDisappear { stop(announce: false) }
    }

    private func displayPath(_ path: String) -> String {
        if path.hasPrefix("Library/") { return "~/" + path }
        return path
    }

    private func reportView(_ report: NotificationHistoryAudit.Report) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            switch report.state {
            case .databaseMissing:
                Text("未发现通知中心数据库（首选与旧版路径均不存在）。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("optimize.notifications.summary")
            case .unavailable(let reason):
                Text("无法核验：\(reason)")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("optimize.notifications.summary")
            case .available(let bytes, let oldCount, let overThreshold):
                Text("数据库大小 \(DashboardFormat.bytes(bytes)) · 30 天前已送达记录 \(oldCount) 条")
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("optimize.notifications.summary")
                Text(overThreshold
                     ? "已达到 50 MB 上游清理阈值（只读统计，未清空）。"
                     : "未达到 50 MB 上游清理阈值。")
                    .font(.caption)
                    .foregroundStyle(overThreshold ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(displayPath(report.databasePath))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Text(NotificationHistoryAudit.note)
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
                await NotificationHistoryAudit.local()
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

// MARK: - F156 数据库可压缩空间

struct DatabaseVacuumView: View {
    let preview: Bool

    @State private var report: DatabaseVacuumAudit.Report?
    @State private var loading = false
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var notice: String?

    init(preview: Bool) {
        self.preview = preview
    }

    static let sampleReport = DatabaseVacuumAudit.Report(
        entries: [
            DatabaseVacuumAudit.Entry(
                id: "Library/Messages/chat.db",
                label: "信息数据库",
                path: "Library/Messages/chat.db",
                fileBytes: 86_000_000,
                pageCount: 21000,
                freelistCount: 1800,
                freeBytes: 7_372_800,
                state: .vacuumCandidate
            ),
            DatabaseVacuumAudit.Entry(
                id: "Library/Mail/V10/MailData/Envelope Index",
                label: "邮件数据库",
                path: "Library/Mail/V10/MailData/Envelope Index",
                fileBytes: 45_000_000,
                pageCount: 11000,
                freelistCount: 100,
                freeBytes: 409_600,
                state: .healthy
            ),
            DatabaseVacuumAudit.Entry(
                id: "Library/Safari/TopSites.db",
                label: "Safari 常用网站数据库",
                path: "Library/Safari/TopSites.db",
                fileBytes: 120 * 1024 * 1024,
                pageCount: 0,
                freelistCount: 0,
                freeBytes: 0,
                state: .tooLarge
            )
        ],
        incomplete: []
    )

    internal var shownReport: DatabaseVacuumAudit.Report? {
        preview ? Self.sampleReport : report
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("邮件、信息与 Safari 数据库可压缩空间（只读）").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                if loading && !preview {
                    ProgressView().controlSize(.small)
                    Button("取消检查", action: { stop() })
                        .accessibilityIdentifier("optimize.vacuum.cancel")
                }
                Button("检查数据库可压缩空间", action: start)
                    .disabled(preview || loading)
                    .accessibilityIdentifier("optimize.vacuum.scan")
            }
            Text("只读解析 Mail、Messages 与 Safari 数据库头部的页数与空闲页，列出可能受益于压缩的候选；不执行 VACUUM、不写入数据库、不关闭或重启应用，也未检查应用是否正在运行。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("optimize.vacuum.notice")
            }
            if let report = shownReport {
                reportView(report)
            } else if loading && !preview {
                ProgressView("正在只读盘点数据库头部…").controlSize(.small)
            } else {
                Text(preview ? "预览不读取本机邮件、信息或 Safari 数据库。" : "尚未检查。点击「检查数据库可压缩空间」开始只读盘点。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .onDisappear { stop(announce: false) }
    }

    private func reportView(_ report: DatabaseVacuumAudit.Report) -> some View {
        let candidates = report.entries.filter { $0.state == .vacuumCandidate }.count
        return VStack(alignment: .leading, spacing: 6) {
            Text("发现数据库 \(report.entries.count) 个 · 可复核候选 \(candidates) 个")
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .accessibilityIdentifier("optimize.vacuum.summary")
            if report.entries.isEmpty {
                Text("在固定路径中未发现可读取的邮件、信息或 Safari 数据库。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(report.entries) { entry in
                        entryRow(entry)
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
                .accessibilityIdentifier("optimize.vacuum.incomplete")
            }
            Text(DatabaseVacuumAudit.note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func entryRow(_ entry: DatabaseVacuumAudit.Entry) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(entry.label).font(.callout.weight(.medium))
                Spacer(minLength: 8)
                badge(entry.state.label, warning: entry.state == .vacuumCandidate)
            }
            Text("~/" + entry.path)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if entry.pageCount > 0 {
                Text("大小 \(DashboardFormat.bytes(entry.fileBytes)) · 空闲页 \(entry.freelistCount)/\(entry.pageCount) · 空闲约 \(DashboardFormat.bytes(entry.freeBytes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("大小 \(DashboardFormat.bytes(entry.fileBytes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .combine)
    }

    private func badge(_ text: String, warning: Bool = false) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(warning ? Color.orange : Color.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().strokeBorder((warning ? Color.orange : Color.secondary).opacity(0.35)))
            .fixedSize(horizontal: false, vertical: true)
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
                DatabaseVacuumAudit.local()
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
