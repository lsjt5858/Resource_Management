import ResourceCore
import SwiftUI

// F122 · 工具本地历史存档只读视图。
// 预览只渲染内置确定性样例，不读取本机目录；实时模式只在点击按钮后于后台任务中
// 盘点固定路径元数据，主线程回写结果，不自动扫描，不删除、不读取文件内容。

struct AIHistoryArchiveView: View {
    let preview: Bool
    @State private var report: AIHistoryArchiveAudit.Report?
    @State private var busy = false
    @State private var notice: String?
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()

    static let sampleReport = AIHistoryArchiveAudit.Report(
        archives: [
            AIHistoryArchiveAudit.Archive(
                id: ".claude/history.jsonl",
                tool: "Claude Code",
                label: "Claude Code 输入历史",
                path: ".claude/history.jsonl",
                isDirectory: false,
                logicalBytes: 64_000,
                isPartial: false,
                lastModified: Date(timeIntervalSince1970: 1_715_000_000)
            ),
            AIHistoryArchiveAudit.Archive(
                id: ".claude/file-history",
                tool: "Claude Code",
                label: "Claude Code 文件历史版本",
                path: ".claude/file-history",
                isDirectory: true,
                logicalBytes: 240_000,
                isPartial: true,
                lastModified: Date(timeIntervalSince1970: 1_714_000_000)
            ),
            AIHistoryArchiveAudit.Archive(
                id: ".codex/history.jsonl",
                tool: "Codex",
                label: "Codex 历史记录",
                path: ".codex/history.jsonl",
                isDirectory: false,
                logicalBytes: 18_000,
                isPartial: false,
                lastModified: Date(timeIntervalSince1970: 1_713_000_000)
            ),
            AIHistoryArchiveAudit.Archive(
                id: ".codex/transcription-history.jsonl",
                tool: "Codex",
                label: "Codex 转录历史",
                path: ".codex/transcription-history.jsonl",
                isDirectory: false,
                logicalBytes: 9_000,
                isPartial: false,
                lastModified: Date(timeIntervalSince1970: 1_712_000_000)
            ),
            AIHistoryArchiveAudit.Archive(
                id: ".codex/archived_sessions",
                tool: "Codex",
                label: "Codex 归档会话",
                path: ".codex/archived_sessions",
                isDirectory: true,
                logicalBytes: 512_000,
                isPartial: false,
                lastModified: Date(timeIntervalSince1970: 1_711_000_000)
            )
        ],
        checked: 5,
        incomplete: []
    )

    init(preview: Bool) {
        self.preview = preview
    }

    internal var shownReport: AIHistoryArchiveAudit.Report? {
        preview ? Self.sampleReport : report
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("工具本地历史存档").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                if busy && !preview {
                    Button("取消") { stop() }
                        .accessibilityIdentifier("ai.historyArchive.cancel")
                }
            }
            Text("仅盘点额外保存的本地历史记录；可能是唯一副本，不删除、不读取内容。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if preview {
                Text("预览样例：不读取本机历史存档。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button("检查本地历史存档") { startScan() }
                    .disabled(preview || busy)
                    .accessibilityIdentifier("ai.historyArchive.scan")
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
            Text("正在盘点本地历史存档…").font(.callout).foregroundStyle(.secondary)
        } else if let shownReport {
            summary(shownReport)
            incompleteSection(shownReport.incomplete)
            if shownReport.archives.isEmpty {
                emptyMessage(shownReport)
            } else {
                archiveList(shownReport.archives)
            }
        } else {
            message("尚未检查。点击「检查本地历史存档」盘点固定路径中的本地历史记录。")
        }
    }

    private func summary(_ report: AIHistoryArchiveAudit.Report) -> some View {
        Text("已检查 \(report.checked) 个固定路径 · 发现存档 \(report.archives.count) 个")
            .font(.callout.weight(.medium))
            .monospacedDigit()
            .accessibilityIdentifier("ai.historyArchive.summary")
    }

    private func emptyMessage(_ report: AIHistoryArchiveAudit.Report) -> some View {
        let text: String
        if report.checked == 0 && !report.incomplete.isEmpty {
            text = "未能完成历史存档检查，请查看上方说明。"
        } else {
            text = "未发现固定路径中的本地历史存档。"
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
            .accessibilityIdentifier("ai.historyArchive.incomplete")
        }
    }

    private func archiveList(_ archives: [AIHistoryArchiveAudit.Archive]) -> some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(archives) { archive in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(archive.tool).font(.callout.weight(.medium))
                        Text(archive.label)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 12)
                        Text(archiveSizeText(archive.logicalBytes, isPartial: archive.isPartial))
                            .font(.caption)
                            .monospacedDigit()
                    }
                    Text(archive.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Text("最近修改：\(archiveActivityText(archive.lastModified))")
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

    private func archiveSizeText(_ bytes: UInt64?, isPartial: Bool) -> String {
        guard let bytes else { return "大小未知" }
        let base = DashboardFormat.bytes(bytes)
        return isPartial ? "至少 \(base)" : base
    }

    private func startScan() {
        guard !preview, !busy else { return }
        let ticket = UUID()
        generation = ticket
        busy = true
        notice = nil
        job = Task { @MainActor in
            let worker = Task.detached(priority: .utility) {
                AIHistoryArchiveAudit.local()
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

// F133 · 已卸载工具残留只读候选视图。
// 预览只渲染内置确定性样例，不读取本机目录；实时模式只在点击按钮后于后台任务中
// 只读核对数据路径与固定安装证据，主线程回写结果，不自动扫描，不删除、不修改。

struct AIUninstalledResidueView: View {
    let preview: Bool
    @State private var report: AIUninstalledResidueAudit.Report?
    @State private var busy = false
    @State private var notice: String?
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()

    static let sampleReport = AIUninstalledResidueAudit.Report(
        residues: [
            AIUninstalledResidueAudit.Residue(
                id: "claude-desktop|Library/Application Support/Claude",
                tool: "Claude Desktop",
                dataPath: "Library/Application Support/Claude",
                logicalBytes: 1_240_000,
                isPartial: false,
                lastModified: Date(timeIntervalSince1970: 1_710_000_000)
            ),
            AIUninstalledResidueAudit.Residue(
                id: "cursor|Library/Application Support/Cursor",
                tool: "Cursor",
                dataPath: "Library/Application Support/Cursor",
                logicalBytes: 640_000,
                isPartial: true,
                lastModified: Date(timeIntervalSince1970: 1_705_000_000)
            ),
            AIUninstalledResidueAudit.Residue(
                id: "ollama|.ollama",
                tool: "Ollama",
                dataPath: ".ollama",
                logicalBytes: 2_048_000,
                isPartial: false,
                lastModified: Date(timeIntervalSince1970: 1_700_000_000)
            )
        ],
        checkedTools: 6,
        incomplete: []
    )

    init(preview: Bool) {
        self.preview = preview
    }

    internal var shownReport: AIUninstalledResidueAudit.Report? {
        preview ? Self.sampleReport : report
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("已卸载工具的残留").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                if busy && !preview {
                    Button("取消") { stop() }
                        .accessibilityIdentifier("ai.uninstalledResidue.cancel")
                }
            }
            Text("数据目录存在，但按固定安装路径未发现证据；这不等于已卸载或可安全删除，本版不删除。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if preview {
                Text("预览样例：不读取本机数据目录与安装路径。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button("检查未找到安装证据的残留") { startScan() }
                    .disabled(preview || busy)
                    .accessibilityIdentifier("ai.uninstalledResidue.scan")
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
            Text("正在核对数据目录与安装证据…").font(.callout).foregroundStyle(.secondary)
        } else if let shownReport {
            summary(shownReport)
            incompleteSection(shownReport.incomplete)
            if shownReport.residues.isEmpty {
                emptyMessage(shownReport)
            } else {
                residueList(shownReport.residues)
            }
        } else {
            message("尚未检查。点击「检查未找到安装证据的残留」开始只读核对。")
        }
    }

    private func summary(_ report: AIUninstalledResidueAudit.Report) -> some View {
        Text("已检查 \(report.checkedTools) 个已知工具 · 候选残留 \(report.residues.count) 个")
            .font(.callout.weight(.medium))
            .monospacedDigit()
            .accessibilityIdentifier("ai.uninstalledResidue.summary")
    }

    private func emptyMessage(_ report: AIUninstalledResidueAudit.Report) -> some View {
        let text: String
        if report.checkedTools == 0 && !report.incomplete.isEmpty {
            text = "未能完成残留检查，请查看上方说明。"
        } else {
            text = "未发现数据目录存在且未找到安装证据的候选残留。"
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
            .accessibilityIdentifier("ai.uninstalledResidue.incomplete")
        }
    }

    private func residueList(_ residues: [AIUninstalledResidueAudit.Residue]) -> some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(residues) { residue in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(residue.tool).font(.callout.weight(.medium))
                        Spacer(minLength: 12)
                        Text(residueSizeText(residue.logicalBytes, isPartial: residue.isPartial))
                            .font(.caption)
                            .monospacedDigit()
                    }
                    Text(residue.dataPath)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Text("最近修改：\(residueActivityText(residue.lastModified))")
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

    private func residueSizeText(_ bytes: UInt64?, isPartial: Bool) -> String {
        guard let bytes else { return "大小未知" }
        let base = DashboardFormat.bytes(bytes)
        return isPartial ? "至少 \(base)" : base
    }

    private func startScan() {
        guard !preview, !busy else { return }
        let ticket = UUID()
        generation = ticket
        busy = true
        notice = nil
        job = Task { @MainActor in
            let worker = Task.detached(priority: .utility) {
                AIUninstalledResidueAudit.local()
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

private func archiveActivityText(_ date: Date?) -> String {
    guard let date else { return "时间未知" }
    return date.formatted(date: .abbreviated, time: .shortened)
}

private func residueActivityText(_ date: Date?) -> String {
    guard let date else { return "时间未知" }
    return date.formatted(date: .abbreviated, time: .shortened)
}
