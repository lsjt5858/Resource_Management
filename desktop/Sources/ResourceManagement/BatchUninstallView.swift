import ResourceCore
import SwiftUI

/// F020 · 批量卸载与仅清理数据界面。
/// 预览使用合成应用与数据候选且禁用操作；实时模式逐项选择处理方式、数据目标与确认。
struct BatchUninstallView: View {
    let preview: Bool
    let apps: [InstalledApp]
    @StateObject private var controller: BatchUninstallController
    @State private var scanning: Set<String> = []
    @State private var confirming = false
    @State private var executing = false
    @AppStorage("appControl.fastUninstall") private var fastUninstall = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(apps: [InstalledApp], preview: Bool) {
        self.preview = preview
        let effectiveApps = preview ? Self.previewApps(apps) : apps
        self.apps = effectiveApps
        if preview {
            let previewController = BatchUninstallController(
                apps: effectiveApps,
                backend: PreviewBatchUninstallBackend()
            )
            previewController.configureForPreview()
            _controller = StateObject(wrappedValue: previewController)
        } else {
            _controller = StateObject(wrappedValue: BatchUninstallController(apps: effectiveApps))
        }
    }

    private static func previewApps(_ apps: [InstalledApp]) -> [InstalledApp] {
        if !apps.isEmpty { return apps }
        return [
            InstalledApp(
                name: "示例笔记",
                path: "/Applications/示例笔记.app",
                bundleID: .value("com.example.notes")
            ),
            InstalledApp(
                name: "示例终端",
                path: "/Applications/示例终端.app",
                bundleID: .value("com.example.terminal")
            )
        ]
    }

    var body: some View {
        let plan = controller.plan()
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("批量卸载与仅清理数据").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                Button("执行所选批量操作") { confirming = true }
                    .disabled(preview || executing || !plan.canProceed)
                    .accessibilityIdentifier("uninstall.batch.execute")
            }
            Text("同批逐项选择「卸载并清理所选数据」或「仅清理数据（保留程序）」；仅清理数据不会移除应用包；数据候选来自只读残留检查，执行前再次校验固定用户数据目录。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if controller.apps.isEmpty {
                Text(preview ? "预览样例：不读取本机应用清单。" : "尚未读取应用清单。请先在软件页读取应用清单。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(controller.apps) { app in
                    appRow(app, plan: plan)
                }
            }

            if !plan.batchIssues.isEmpty {
                Text(plan.batchIssues.map(\.message).joined(separator: " "))
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("uninstall.batch.planIssues")
            } else if !plan.items.isEmpty {
                Text("已选 \(plan.items.count) 个应用 · 卸载并清理 \(plan.removeAppCount) 个 · 仅清理数据 \(plan.clearDataOnlyCount) 个 · 数据目标 \(plan.dataTargetCount) 个 · 就绪 \(plan.readyCount)/\(plan.items.count)")
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("uninstall.batch.summary")
                ForEach(plan.items) { item in
                    if !item.isReady {
                        Text("\(item.name)：\(item.issues.map(\.message).joined(separator: " "))")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if let lastMessage = controller.lastMessage {
                Text(lastMessage)
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("uninstall.batch.notice")
            }
            let resultList = controller.results.values.sorted { $0.name < $1.name }
            if !resultList.isEmpty && !fastUninstall {
                VStack(alignment: .leading, spacing: 4) {
                    Text("最近执行结果").font(.callout.weight(.semibold))
                    ForEach(resultList) { result in
                        Text(result.title)
                            .font(.caption)
                            .foregroundStyle(resultColor(result.outcome))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .transition(.opacity)
                .accessibilityIdentifier("uninstall.batch.results")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary))
        .animation(fastUninstall || reduceMotion ? nil : .easeOut(duration: 0.2), value: controller.results.values.map(\.title).sorted())
        .accessibilityIdentifier("uninstall.batch.section")
        .onChange(of: apps.map(\.id)) { _, _ in
            guard !preview else { return }
            controller.updateApps(apps)
        }
        .confirmationDialog(
            "执行所选批量操作？",
            isPresented: $confirming,
            titleVisibility: .visible
        ) {
            Button("执行", role: .destructive) {
                confirming = false
                executing = true
                Task { @MainActor in
                    _ = await controller.executeQueued()
                    executing = false
                }
            }
            Button("取消", role: .cancel) { confirming = false }
        } message: {
            Text("将按逐项选择把应用包和/或所选数据移到废纸篓；仅清理数据会保留应用包，正在运行的应用会被阻止。")
        }
    }

    @ViewBuilder
    private func appRow(_ app: InstalledApp, plan: UninstallBatchPlanner.Plan) -> some View {
        let isSelected = controller.selectedAppIDs.contains(app.id)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Button {
                    controller.setSelected(!isSelected, for: app.id)
                } label: {
                    Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                }
                .buttonStyle(.plain)
                .disabled(preview)
                .accessibilityIdentifier("uninstall.batch.select.\(app.id)")
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.name).font(.callout.weight(.medium)).lineLimit(1)
                    Text(app.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            if fastUninstall, let result = controller.results[app.id] {
                Text(result.title).font(.caption).foregroundStyle(resultColor(result.outcome))
            }
            if isSelected {
                Picker(
                    "处理方式",
                    selection: Binding(
                        get: { controller.mode(for: app.id) },
                        set: { controller.setMode($0, for: app.id) }
                    )
                ) {
                    ForEach(UninstallBatchPlanner.Mode.allCases, id: \.rawValue) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                .disabled(preview)
                .accessibilityIdentifier("uninstall.batch.mode.\(app.id)")

                HStack(spacing: 8) {
                    Button("读取残留候选") {
                        startScan(app)
                    }
                    .disabled(preview || scanning.contains(app.id))
                    .accessibilityIdentifier("uninstall.batch.scan.\(app.id)")
                    if scanning.contains(app.id) {
                        ProgressView().controlSize(.small)
                    }
                }

                let findings = controller.findingsByApp[app.id] ?? []
                if findings.isEmpty {
                    Text(preview ? "预览样例：不读取本机用户目录。" : "尚未读取数据候选。点击「读取残留候选」只读检查固定用户目录。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(findings) { finding in
                            Button {
                                controller.toggleTarget(finding.path, for: app.id)
                            } label: {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Image(systemName: controller.isTargetSelected(finding.path, for: app.id)
                                          ? "checkmark.square.fill" : "square")
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("\(finding.category) · \(finding.clue)")
                                            .font(.caption)
                                        Text("~/" + finding.path)
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(preview)
                            .accessibilityIdentifier("uninstall.batch.target.\(finding.id)")
                        }
                    }
                }

                Toggle(
                    "已确认本项操作",
                    isOn: Binding(
                        get: { controller.isConfirmed(app.id) },
                        set: { controller.setConfirmed($0, for: app.id) }
                    )
                )
                .disabled(preview)
                .accessibilityIdentifier("uninstall.batch.confirm.\(app.id)")

                if let item = plan.items.first(where: { $0.appPath == app.path }), !item.isReady {
                    Text(item.issues.map(\.message).joined(separator: " "))
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
    }

    private func startScan(_ app: InstalledApp) {
        guard !preview, !scanning.contains(app.id) else { return }
        scanning.insert(app.id)
        Task { @MainActor in
            _ = await controller.scanRemnants(for: app.id)
            scanning.remove(app.id)
        }
    }

    private func resultColor(_ outcome: BatchUninstallOutcome) -> Color {
        switch outcome {
        case .removedAppAndData, .clearedData: return .green
        case .removedAppWithDataFailures, .blocked, .failed: return .orange
        }
    }
}
