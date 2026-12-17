import ResourceCore
import SwiftUI

// F006 / F007 · 清理与回收只读审查视图。
// 预览模式只显示内置合成样例，不读取宿主目录；实时模式不在 onAppear 自动检查，
// 只有用户点击按钮后才在后台执行只读盘点，主线程回写结果。两个视图都不提供
// 清空、删除或清理入口，离开页面时取消并清理后台任务。

struct TrashReviewF006View: View {
    let preview: Bool

    @State private var report: TrashReviewAudit.Report?
    @State private var busy = false
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var notice: String?

    init(preview: Bool) {
        self.preview = preview
    }

    static let sampleReport = TrashReviewAudit.Report(
        sources: [
            TrashReviewAudit.Source(
                id: "user-trash",
                label: "用户废纸篓",
                path: "/示例用户/.Trash",
                exists: true,
                itemCount: 4,
                logicalBytes: 48_234_496,
                isPartial: true,
                lastModified: Date(timeIntervalSince1970: 1_797_000_000)
            ),
            TrashReviewAudit.Source(
                id: "icloud-trash",
                label: "iCloud 云盘废纸篓",
                path: "/示例用户/Library/Mobile Documents/com~apple~CloudDocs/.Trash",
                exists: true,
                itemCount: 2,
                logicalBytes: 3_145_728,
                isPartial: false,
                lastModified: Date(timeIntervalSince1970: 1_796_900_000)
            )
        ],
        incomplete: ["用户废纸篓：跳过 1 个符号链接（未跟随）"]
    )

    private var shownReport: TrashReviewAudit.Report? {
        preview ? Self.sampleReport : report
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            controls
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("cleanup.trashReview.notice")
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onDisappear { stop(announce: false) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("废纸篓占用审查（只读）").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
            }
            Text("只读统计，不清空、不删除，不读取文件内容；iCloud 废纸篓可能受云端同步影响，本版不执行清空。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            if busy && !preview {
                ProgressView().controlSize(.small)
                Button("取消检查") { stop(announce: true) }
                    .accessibilityIdentifier("cleanup.trashReview.cancel")
            }
            Button("检查废纸篓占用") { startScan() }
                .disabled(preview || busy)
                .accessibilityIdentifier("cleanup.trashReview.scan")
        }
    }

    @ViewBuilder
    private var content: some View {
        if busy && !preview {
            ProgressView("正在只读统计废纸篓占用…").controlSize(.small)
        } else if let shownReport {
            reportView(shownReport)
        } else {
            Text(
                preview
                    ? "预览不读取本机废纸篓。"
                    : "尚未检查。点击「检查废纸篓占用」开始只读统计。"
            )
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    private func reportView(_ report: TrashReviewAudit.Report) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let stateMessage = stateMessage(for: report) {
                Text(stateMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(report.sources) { source in
                    sourceRow(source)
                }
            }
            if !report.incomplete.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("未完整统计").font(.caption.weight(.semibold))
                    ForEach(report.incomplete, id: \.self) { note in
                        Text("· \(note)").font(.caption)
                    }
                }
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("cleanup.trashReview.incomplete")
            }
        }
    }

    private func stateMessage(for report: TrashReviewAudit.Report) -> String? {
        let existing = report.sources.filter(\.exists)
        if existing.isEmpty {
            return "未发现废纸篓目录：用户废纸篓与 iCloud 云盘废纸篓均不存在或不可作为目录读取。"
        }
        if existing.allSatisfy({ $0.itemCount == 0 && !$0.isPartial }) {
            return "废纸篓为空：已发现的废纸篓目录中没有项目。"
        }
        if existing.allSatisfy({ $0.itemCount == 0 && $0.isPartial }) {
            return "废纸篓目录未能完整读取，请查看下方未完整统计说明。"
        }
        return nil
    }

    private func sourceRow(_ source: TrashReviewAudit.Source) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(source.label).font(.callout.weight(.medium))
                Spacer(minLength: 8)
                Text(existenceLabel(source))
                    .font(.caption)
                    .foregroundStyle(source.exists ? Color.secondary : Color.orange)
            }
            Text(source.path)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            HStack(alignment: .top, spacing: 18) {
                ReviewSummaryItem(title: "顶层项目", value: "\(source.itemCount) 项")
                ReviewSummaryItem(title: "逻辑大小", value: sizeDescription(source))
                ReviewSummaryItem(title: "最近修改", value: dateDescription(source))
            }
            if let detail = emptyDetail(source) {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(source.isPartial ? Color.orange : Color.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    private func existenceLabel(_ source: TrashReviewAudit.Source) -> String {
        if source.exists { return "存在" }
        return source.isPartial ? "不可用" : "不存在"
    }

    private func emptyDetail(_ source: TrashReviewAudit.Source) -> String? {
        if !source.exists && !source.isPartial {
            return "未发现该废纸篓目录。"
        }
        if !source.exists && source.isPartial {
            return "该位置不是可读取的废纸篓目录（未跟随符号链接）。"
        }
        if source.exists && source.itemCount == 0 && !source.isPartial {
            return "空废纸篓。"
        }
        if source.exists && source.itemCount == 0 && source.isPartial {
            return "未能读取任何项目，占用未知或为下界。"
        }
        return nil
    }

    private func sizeDescription(_ source: TrashReviewAudit.Source) -> String {
        guard let bytes = source.logicalBytes else {
            return source.exists ? "大小未能测量（部分）" : "—"
        }
        let measured = DashboardFormat.bytes(bytes)
        return source.isPartial ? "至少 \(measured)（部分）" : measured
    }

    private func dateDescription(_ source: TrashReviewAudit.Source) -> String {
        guard let date = source.lastModified else { return "—" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private func startScan() {
        guard !preview, !busy else { return }
        let ticket = generation
        report = nil
        notice = nil
        busy = true
        job = Task { @MainActor in
            let result = await Task.detached(priority: .utility) {
                TrashReviewAudit.local()
            }.value
            guard !Task.isCancelled, generation == ticket else { return }
            report = result
            busy = false
            job = nil
        }
    }

    private func stop(announce: Bool) {
        guard busy || job != nil else { return }
        generation = UUID()
        job?.cancel()
        job = nil
        busy = false
        if announce { notice = "已取消检查，未更新结果。" }
    }
}

struct LocalSnapshotsF007View: View {
    let preview: Bool

    @State private var report: LocalSnapshotAudit.Report?
    @State private var busy = false
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var notice: String?

    init(preview: Bool) {
        self.preview = preview
    }

    static let sampleReport = LocalSnapshotAudit.parse(
        """
        Snapshots for disk /:
        com.apple.TimeMachine.2026-12-17-180000.local
        com.apple.TimeMachine.2026-12-16-120000.local
        com.apple.TimeMachine.2026-12-15-090000.local
        """
    )

    private var shownReport: LocalSnapshotAudit.Report? {
        preview ? Self.sampleReport : report
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            controls
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("cleanup.localSnapshots.notice")
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onDisappear { stop(announce: false) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("本地快照盘点（只读）").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
            }
            Text("仅列出本机 Time Machine 本地快照，不删除快照，也未区分系统可清除空间、Time Machine 备份盘或第三方快照；不执行清理。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            if busy && !preview {
                ProgressView().controlSize(.small)
                Button("取消检查") { stop(announce: true) }
                    .accessibilityIdentifier("cleanup.localSnapshots.cancel")
            }
            Button("检查本地快照") { startScan() }
                .disabled(preview || busy)
                .accessibilityIdentifier("cleanup.localSnapshots.scan")
        }
    }

    @ViewBuilder
    private var content: some View {
        if busy && !preview {
            ProgressView("正在只读查询本地快照…").controlSize(.small)
        } else if let shownReport {
            reportView(shownReport)
        } else {
            Text(
                preview
                    ? "预览不读取本机快照。"
                    : "尚未检查。点击「检查本地快照」开始只读盘点。"
            )
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    private func reportView(_ report: LocalSnapshotAudit.Report) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 18) {
                ReviewSummaryItem(title: "可用状态", value: report.isAvailable ? "可用" : "不可用")
                if report.isAvailable {
                    ReviewSummaryItem(title: "本地快照", value: "\(report.snapshots.count) 个")
                }
            }
            if !report.isAvailable {
                Text("无法读取本地快照：\(report.message ?? "原因未知")")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("cleanup.localSnapshots.unavailable")
            } else if report.snapshots.isEmpty {
                Text(report.message ?? "未发现本地 Time Machine 快照。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("cleanup.localSnapshots.empty")
            } else {
                if let message = report.message {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(report.snapshots) { snapshot in
                        snapshotRow(snapshot)
                    }
                }
            }
        }
    }

    private func snapshotRow(_ snapshot: LocalSnapshotAudit.Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(snapshot.name)
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Text("快照日期：\(snapshotDateDescription(snapshot.date))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    private func snapshotDateDescription(_ date: Date?) -> String {
        guard let date else { return "日期未识别" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private func startScan() {
        guard !preview, !busy else { return }
        let ticket = generation
        report = nil
        notice = nil
        busy = true
        let worker = Task.detached(priority: .utility) {
            await LocalSnapshotAudit.local()
        }
        job = Task { @MainActor in
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, generation == ticket else { return }
            report = result
            busy = false
            job = nil
        }
    }

    private func stop(announce: Bool) {
        guard busy || job != nil else { return }
        generation = UUID()
        job?.cancel()
        job = nil
        busy = false
        if announce { notice = "已取消检查，未更新结果。" }
    }
}

private struct ReviewSummaryItem: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout.weight(.medium))
        }
    }
}
