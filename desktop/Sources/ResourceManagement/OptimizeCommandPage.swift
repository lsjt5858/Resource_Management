import ResourceCore
import SwiftUI

struct OptimizeCommandPage: View {
    let preview: Bool
    @State private var run: UUID?
    @State private var report: AppCommandAudit.Report?
    @State private var failure: String?
    @State private var showingMaintenance = false

    var body: some View {
        Group {
            if showingMaintenance {
                VStack(spacing: 0) {
                    HStack {
                        Button("返回优化首页") { showingMaintenance = false }
                            .accessibilityIdentifier("optimize.maintenance.back")
                        Spacer()
                    }.padding(.horizontal, 24).padding(.top, 14)
                    MaintenanceAuditPage(preview: preview)
                }
            } else if let report {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Button("返回优化首页") { self.report = nil }
                        Spacer()
                        Button("重新检查", action: start)
                    }
                    Text("失效命令检查").font(.title.bold())
                    Text("仅检查命令链接。目标 App 路径不存在，可能已移走或卸载；不会运行或删除命令。")
                        .foregroundStyle(.secondary)
                    if !report.incomplete.isEmpty { Text("部分目录未完整核实：" + report.incomplete.joined(separator: "、")).foregroundStyle(.orange) }
                    if report.checked.isEmpty { Text("没有可检查的命令目录。") }
                    else if report.findings.isEmpty { Text("在已检查范围内，没有发现指向缺失 App 的命令链接。") }
                    else { Text("待复核：\(report.findings.count) 个命令链接").font(.headline) }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(report.findings) { row in
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(URL(fileURLWithPath: row.id).lastPathComponent).font(.headline)
                                    Text("命令：" + row.id); Text("指向：" + row.target); Text("未找到：" + row.bundle)
                                }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(14)
                                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if !report.checked.isEmpty { Text("已检查：" + report.checked.joined(separator: "、")).font(.caption).foregroundStyle(.secondary) }
                }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                DashboardHero(page: .optimize, note: failure ?? "查看可用的维护任务，确认后才会执行。") {
                    if run != nil { ProgressView("正在检查…") }
                    else {
                        VStack(spacing: 12) {
                            Button("优化 Mac") { showingMaintenance = true }
                                .buttonStyle(DashboardHeroButtonStyle(sampleAppearance: preview))
                                .accessibilityIdentifier("optimize.maintenanceAudit")
                            Button("检查失效命令…", action: start)
                                .buttonStyle(.link).font(.caption).disabled(preview)
                                .accessibilityIdentifier("optimize.commandAudit")
                        }
                    }
                }
            }
        }.task(id: run) {
            guard let token = run else { return }
            let task = Task.detached(priority: .utility) { try AppCommandAudit.local() }
            do {
                let value = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                guard !Task.isCancelled, run == token else { return }; report = value
            } catch { if !Task.isCancelled, run == token { failure = "检查中断，请重试。" } }
            if run == token { run = nil }
        }
    }
    private func start() { guard !preview, run == nil else { return }; report = nil; failure = nil; run = UUID() }
}
