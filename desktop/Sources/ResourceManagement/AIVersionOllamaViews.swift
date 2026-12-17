import ResourceCore
import SwiftUI

/// F134: read-only view of managed AI tool version directories.
/// Live scans only start after an explicit button click and never read the host
/// from `onAppear`, delete files, inspect processes, or run commands.
struct AIAgentVersionsView: View {
    let preview: Bool
    @State private var report: AIAgentVersionsAudit.Report?
    @State private var loading = false
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()

    init(preview: Bool) {
        self.preview = preview
    }

    private var displayed: AIAgentVersionsAudit.Report? {
        preview ? Self.sampleReport : report
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("AI 工具旧版本").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                if loading {
                    ProgressView().controlSize(.small)
                    Button("取消") { stop() }
                        .controlSize(.small)
                        .accessibilityIdentifier("ai.versions.cancel")
                }
                Button("检查 AI 工具旧版本") { start() }
                    .disabled(preview || loading)
                    .accessibilityIdentifier("ai.versions.scan")
            }
            Text("仅读取版本目录与命令符号链接；未删除、未退出进程、未检查占用。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onDisappear { stop() }
    }

    @ViewBuilder private var content: some View {
        if let displayed {
            reportView(displayed)
        } else if loading {
            Text("正在只读检查版本目录…")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else {
            Text("尚未检查。点击「检查 AI 工具旧版本」只读查看受管版本目录与活动命令链接。")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func reportView(_ report: AIAgentVersionsAudit.Report) -> some View {
        if report.tools.isEmpty {
            message("未发现受管版本目录或未安装。")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(report.tools) { tool in
                    toolView(tool)
                }
            }
        }
    }

    private func toolView(_ tool: AIAgentVersionsAudit.ToolReport) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(tool.tool).font(.callout.weight(.medium))
                Spacer(minLength: 12)
                if tool.activeState == .verified, let version = tool.activeVersion {
                    Text("当前版本：\(version)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    badge("当前版本未核验", warning: true)
                }
            }
            Text(tool.versionsRoot)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            if tool.activeState == .verified, let version = tool.activeVersion {
                Text("活动命令指向版本：\(version)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("当前版本未核验，未判定旧版本。" + (tool.activeReason.map { "原因：\($0)" } ?? ""))
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if tool.entries.isEmpty {
                message("版本目录为空。")
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(tool.entries) { entry in
                        entryRow(entry)
                    }
                }
            }
            if !tool.incomplete.isEmpty {
                Text("未完整读取：" + tool.incomplete.joined(separator: "；"))
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("ai.versions.tool.\(tool.id)")
    }

    private func entryRow(_ entry: AIAgentVersionsAudit.Entry) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(entry.name).font(.callout.monospaced())
                Spacer(minLength: 12)
                Text(entry.logicalBytes.map { DashboardFormat.bytes($0) } ?? "大小未测得")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Text(entry.lastModified.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "修改时间未知")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if entry.isActive { badge("当前") }
                if entry.isKeptNewest { badge("保留最新") }
                if entry.isOldCandidate { badge("旧版本候选", warning: true) }
            }
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
    }

    private func badge(_ text: String, warning: Bool = false) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(warning ? Color.orange : Color.secondary)
    }

    private func start() {
        guard !preview, !loading, job == nil else { return }
        let ticket = UUID()
        generation = ticket
        report = nil
        loading = true
        job = Task { @MainActor in
            defer {
                if generation == ticket {
                    loading = false
                    job = nil
                }
            }
            let worker = Task.detached(priority: .utility) {
                AIAgentVersionsAudit.local()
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

    private func stop() {
        guard loading || job != nil else { return }
        generation = UUID()
        job?.cancel()
        job = nil
        loading = false
    }

    private static let sampleReport = AIAgentVersionsAudit.Report(tools: [
        AIAgentVersionsAudit.ToolReport(
            id: "claude",
            tool: "Claude Code",
            versionsRoot: ".local/share/claude/versions",
            activeState: .verified,
            activeVersion: "2.1.4",
            activeReason: nil,
            entries: [
                AIAgentVersionsAudit.Entry(
                    id: "2.1.4",
                    name: "2.1.4",
                    logicalBytes: 184_320_000,
                    lastModified: Date(timeIntervalSince1970: 1_759_827_200),
                    isActive: true,
                    isKeptNewest: true,
                    isOldCandidate: false
                ),
                AIAgentVersionsAudit.Entry(
                    id: "2.0.9",
                    name: "2.0.9",
                    logicalBytes: 176_160_000,
                    lastModified: Date(timeIntervalSince1970: 1_757_321_600),
                    isActive: false,
                    isKeptNewest: false,
                    isOldCandidate: true
                ),
                AIAgentVersionsAudit.Entry(
                    id: "2.0.1",
                    name: "2.0.1",
                    logicalBytes: 171_540_480,
                    lastModified: Date(timeIntervalSince1970: 1_754_208_000),
                    isActive: false,
                    isKeptNewest: false,
                    isOldCandidate: true
                )
            ],
            incomplete: []
        ),
        AIAgentVersionsAudit.ToolReport(
            id: "cursor-agent",
            tool: "Cursor Agent",
            versionsRoot: ".local/share/cursor-agent/versions",
            activeState: .activeLinkMissing,
            activeVersion: nil,
            activeReason: "未找到活动命令链接",
            entries: [
                AIAgentVersionsAudit.Entry(
                    id: "0.48.7",
                    name: "0.48.7",
                    logicalBytes: 92_274_688,
                    lastModified: Date(timeIntervalSince1970: 1_759_568_000),
                    isActive: false,
                    isKeptNewest: true,
                    isOldCandidate: false
                ),
                AIAgentVersionsAudit.Entry(
                    id: "0.47.2",
                    name: "0.47.2",
                    logicalBytes: 88_080_384,
                    lastModified: Date(timeIntervalSince1970: 1_756_544_000),
                    isActive: false,
                    isKeptNewest: false,
                    isOldCandidate: false
                )
            ],
            incomplete: []
        ),
        AIAgentVersionsAudit.ToolReport(
            id: "cursor-agent-worker",
            tool: "Cursor Agent（桌面内置）",
            versionsRoot: "Library/Application Support/Cursor/User/globalStorage/anysphere.cursor-agent-worker/agent-cli/.local/share/cursor-agent/versions",
            activeState: .unresolved,
            activeVersion: nil,
            activeReason: "活动命令指向版本目录之外",
            entries: [
                AIAgentVersionsAudit.Entry(
                    id: "0.48.1",
                    name: "0.48.1",
                    logicalBytes: nil,
                    lastModified: Date(timeIntervalSince1970: 1_758_963_200),
                    isActive: false,
                    isKeptNewest: true,
                    isOldCandidate: false
                )
            ],
            incomplete: ["0.48.1：包含符号链接或特殊文件，大小未计"]
        ),
        AIAgentVersionsAudit.ToolReport(
            id: "copilot",
            tool: "GitHub Copilot CLI",
            versionsRoot: ".copilot/pkg/universal",
            activeState: .activeLinkMissing,
            activeVersion: nil,
            activeReason: "活动命令不是符号链接",
            entries: [],
            incomplete: []
        )
    ])
}

/// F135: read-only view of Ollama model manifests, filtered only by manifest
/// modification time. Nothing is deleted and `ollama` is never executed.
struct OllamaModelsView: View {
    let preview: Bool
    @State private var days = 90
    @State private var report: OllamaModelAudit.Report?
    @State private var loading = false
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()

    private static let retentionOptions = [30, 90, 180, 365]
    private static let sampleNow = Date(timeIntervalSince1970: 1_760_000_000)

    init(preview: Bool) {
        self.preview = preview
    }

    private var displayed: OllamaModelAudit.Report? {
        preview ? Self.sampleReport : report
    }

    private var referenceNow: Date {
        preview ? Self.sampleNow : Date()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("长期未更新的 Ollama 模型").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                if loading {
                    ProgressView().controlSize(.small)
                    Button("取消") { stop() }
                        .controlSize(.small)
                        .accessibilityIdentifier("ai.ollama.cancel")
                }
                Button("检查 Ollama 模型") { start() }
                    .disabled(preview || loading)
                    .accessibilityIdentifier("ai.ollama.scan")
            }
            HStack(spacing: 8) {
                Text("保留期").font(.caption).foregroundStyle(.secondary)
                Picker("保留期", selection: $days) {
                    ForEach(Self.retentionOptions, id: \.self) { value in
                        Text("\(value) 天").tag(value)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 320)
                .disabled(loading)
                .accessibilityIdentifier("ai.ollama.days")
            }
            Text("仅按清单修改时间筛选，不代表实际调用历史；不删除模型，未执行 ollama。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onDisappear { stop() }
    }

    @ViewBuilder private var content: some View {
        if let displayed {
            reportView(displayed, now: referenceNow)
        } else if loading {
            Text("正在只读解析 Ollama 模型清单…")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else {
            Text("尚未检查。选择保留期后点击「检查 Ollama 模型」只读解析本机模型清单。")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func reportView(_ report: OllamaModelAudit.Report, now: Date) -> some View {
        let candidates = OllamaModelAudit.candidates(report, olderThanDays: days, now: now)
        let candidateIDs = Set(candidates.map(\.id))
        return VStack(alignment: .leading, spacing: 8) {
            if report.models.isEmpty {
                message("未发现 Ollama 模型：没有读到可解析的模型清单。")
            } else {
                summary(report: report, candidates: candidates)
                if candidates.isEmpty {
                    message("模型总数 \(report.models.count)，暂未发现清单超过 \(days) 天未更新的候选模型。")
                }
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(report.models) { model in
                        modelRow(model, isCandidate: candidateIDs.contains(model.id), now: now)
                    }
                }
            }
            if !report.incomplete.isEmpty {
                Text("未完整读取：" + report.incomplete.joined(separator: "；"))
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func summary(report: OllamaModelAudit.Report, candidates: [OllamaModelAudit.Model]) -> some View {
        let bytes = candidates.reduce(into: UInt64(0)) { total, model in
            guard let value = model.logicalBytes else { return }
            let (sum, overflow) = total.addingReportingOverflow(value)
            total = overflow ? .max : sum
        }
        let hasMeasured = candidates.contains { $0.logicalBytes != nil }
        let partial = candidates.contains { $0.isPartial || $0.missingBlobs > 0 || $0.logicalBytes == nil }
        let sizeText: String
        if candidates.isEmpty {
            sizeText = DashboardFormat.bytes(0)
        } else if !hasMeasured {
            sizeText = "未测得"
        } else if partial {
            sizeText = "至少 " + DashboardFormat.bytes(bytes) + "（部分缺失 blob，仅为已测下界）"
        } else {
            sizeText = DashboardFormat.bytes(bytes)
        }

        return VStack(alignment: .leading, spacing: 2) {
            Text("模型总数：\(report.models.count) · 候选：\(candidates.count) · 候选逻辑大小：\(sizeText)")
                .font(.callout)
                .monospacedDigit()
                .accessibilityIdentifier("ai.ollama.summary")
            if partial && hasMeasured {
                Text("部分候选缺失 blob 或未能完整测量，候选大小仅统计已找到的 blob。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func modelRow(_ model: OllamaModelAudit.Model, isCandidate: Bool, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(model.name).font(.callout.weight(.medium))
                Spacer(minLength: 12)
                if isCandidate { badge("候选", warning: true) }
                if model.isPartial { badge("部分") }
            }
            Text(model.id)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            HStack(spacing: 12) {
                Text("清单修改：\(model.manifestModified.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "未知")")
                Text("逻辑大小：\(sizeText(model))")
                if model.missingBlobs > 0 {
                    Text("缺失 blob：\(model.missingBlobs)")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Text(reasonText(model, isCandidate: isCandidate, now: now))
                .font(.caption)
                .foregroundStyle(isCandidate ? Color.orange : Color.secondary)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .combine)
    }

    private func sizeText(_ model: OllamaModelAudit.Model) -> String {
        guard let bytes = model.logicalBytes else { return "未测得" }
        if model.missingBlobs > 0 || model.isPartial {
            return "至少 " + DashboardFormat.bytes(bytes)
        }
        return DashboardFormat.bytes(bytes)
    }

    private func reasonText(_ model: OllamaModelAudit.Model, isCandidate: Bool, now: Date) -> String {
        if isCandidate {
            return "清单超过 \(days) 天未更新"
        }
        guard let modified = model.manifestModified else {
            return "缺少清单修改时间，不列为候选"
        }
        let age = now.timeIntervalSince(modified)
        if age < 0 {
            return "清单修改时间晚于当前时间，不列为候选"
        }
        if age < Double(max(0, days)) * 86_400 {
            return "清单在 \(days) 天内更新过，不列为候选"
        }
        return "未列为候选"
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
    }

    private func badge(_ text: String, warning: Bool = false) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(warning ? Color.orange : Color.secondary)
    }

    private func start() {
        guard !preview, !loading, job == nil else { return }
        let ticket = UUID()
        generation = ticket
        report = nil
        loading = true
        job = Task { @MainActor in
            defer {
                if generation == ticket {
                    loading = false
                    job = nil
                }
            }
            let worker = Task.detached(priority: .utility) {
                OllamaModelAudit.local()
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

    private func stop() {
        guard loading || job != nil else { return }
        generation = UUID()
        job?.cancel()
        job = nil
        loading = false
    }

    private static let sampleReport: OllamaModelAudit.Report = {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let day: TimeInterval = 86_400
        return OllamaModelAudit.Report(
            models: [
                OllamaModelAudit.Model(
                    id: "registry.ollama.ai/library/qwen2.5-coder/latest",
                    name: "qwen2.5-coder:latest",
                    manifestModified: now.addingTimeInterval(-45 * day),
                    logicalBytes: 4_681_574_400,
                    missingBlobs: 0,
                    isPartial: false
                ),
                OllamaModelAudit.Model(
                    id: "registry.ollama.ai/library/llama3/latest",
                    name: "llama3:latest",
                    manifestModified: now.addingTimeInterval(-200 * day),
                    logicalBytes: 4_661_225_472,
                    missingBlobs: 1,
                    isPartial: true
                ),
                OllamaModelAudit.Model(
                    id: "registry.ollama.ai/library/nomic-embed-text/latest",
                    name: "nomic-embed-text:latest",
                    manifestModified: now.addingTimeInterval(-500 * day),
                    logicalBytes: 274_301_952,
                    missingBlobs: 0,
                    isPartial: false
                )
            ],
            incomplete: ["registry.ollama.ai/library/llama3/latest：缺失 blob 1 个"]
        )
    }()
}
