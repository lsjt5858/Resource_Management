import ResourceCore
import SwiftUI

/// F132: read-only view of AI Hook and MCP config references. Live scans only
/// start after an explicit button click and never modify host files.
struct AIHookMCPAuditView: View {
    let preview: Bool
    @State private var report: AIHookMCPAudit.Report?
    @State private var scanning = false
    @State private var failure: String?
    @State private var generation = UUID()
    @State private var job: Task<Void, Never>?

    init(preview: Bool) {
        self.preview = preview
    }

    private var displayed: AIHookMCPAudit.Report? {
        preview ? Self.sampleReport : report
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("失效的 Hook 与 MCP").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                Button("扫描 Hook 与 MCP") { start() }
                    .disabled(preview || scanning)
                    .accessibilityIdentifier("ai.hookMCP.scan")
            }
            Text("只读检查 Claude Code 与 Cursor 的 JSON 配置中引用的脚本或程序路径是否存在。不判断脚本内容、参数或服务可用性；不备份、不修改、不删除配置。")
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
        } else if scanning {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在检查配置…").font(.callout).foregroundStyle(.secondary)
                Button("取消") { cancel() }
                    .controlSize(.small)
                    .accessibilityIdentifier("ai.hookMCP.cancel")
            }
        } else if let failure {
            message(failure)
        } else {
            message("尚未扫描。点击「扫描 Hook 与 MCP」只读检查本机配置。")
        }
    }

    @ViewBuilder private func reportView(_ report: AIHookMCPAudit.Report) -> some View {
        if report.configsChecked.isEmpty && report.findings.isEmpty {
            message("没有找到可检查的 Claude Code 或 Cursor 配置文件。")
        } else if report.findings.isEmpty {
            message("已检查的配置中未发现引用缺失脚本或程序的条目。")
        } else {
            sectionTitle("待复核（\(report.findings.count)）")
            VStack(alignment: .leading, spacing: 8) {
                ForEach(report.findings) { finding in
                    findingRow(finding)
                }
            }
        }

        if !report.configsChecked.isEmpty {
            sectionTitle("已检查配置（\(report.configsChecked.count)）")
            pathList(report.configsChecked, monospaced: true, secondary: true)
        }

        Text("无法核验的裸命令/非路径命令：\(report.skippedCommands) 条")
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("ai.hookMCP.skipped")

        if !report.unreadable.isEmpty {
            sectionTitle("未能读取（\(report.unreadable.count)）")
            pathList(report.unreadable, monospaced: false, secondary: true)
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.subheadline.weight(.semibold))
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
    }

    private func pathList(_ paths: [String], monospaced: Bool, secondary: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(paths, id: \.self) { path in
                Text(path)
                    .font(monospaced ? .caption.monospaced() : .caption)
                    .foregroundStyle(secondary ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    .textSelection(.enabled)
            }
        }
    }

    private func findingRow(_ finding: AIHookMCPAudit.Finding) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(finding.tool).font(.callout.weight(.medium))
                Text(finding.kind.rawValue)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Text(finding.entry).font(.caption).foregroundStyle(.secondary)
            }
            Text("引用路径：\(finding.command)")
                .font(.caption.monospaced())
                .textSelection(.enabled)
            Text("配置：\(finding.configPath)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }

    private func start() {
        guard !preview, !scanning else { return }
        let ticket = UUID()
        generation = ticket
        scanning = true
        failure = nil
        report = nil
        job = Task { @MainActor in
            let result = await Task.detached(priority: .utility) {
                AIHookMCPAudit.local()
            }.value
            guard generation == ticket, !Task.isCancelled else { return }
            report = result
            scanning = false
            job = nil
        }
    }

    private func cancel() {
        guard scanning else { return }
        generation = UUID()
        job?.cancel()
        job = nil
        scanning = false
        failure = "已取消扫描。"
    }

    private func stop() {
        guard scanning || job != nil else { return }
        generation = UUID()
        job?.cancel()
        job = nil
        scanning = false
    }

    private static let sampleReport = AIHookMCPAudit.Report(
        findings: [
            .init(
                id: ".claude/settings.json|Hook|PreToolUse|1",
                tool: "Claude Code",
                configPath: ".claude/settings.json",
                kind: .hook,
                entry: "PreToolUse",
                command: "~/scripts/pre-tool-check.sh"
            ),
            .init(
                id: ".cursor/mcp.json|MCP|filesystem|1",
                tool: "Cursor",
                configPath: ".cursor/mcp.json",
                kind: .mcp,
                entry: "filesystem",
                command: "/opt/homebrew/bin/mcp-filesystem"
            )
        ],
        configsChecked: [".claude/settings.json", ".cursor/mcp.json"],
        unreadable: [".cursor/hooks.json: JSON 无法解析"],
        skippedCommands: 2
    )
}
