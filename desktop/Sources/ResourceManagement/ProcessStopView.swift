import ResourceCore
import SwiftUI

/// F053 · 进程停止与强退界面。
/// 仅对进程榜中显示的进程提供请求停止/强制退出；强制退出与批量停止需确认。
struct ProcessStopView: View {
    let ranking: ProcessRanking?
    let preview: Bool

    var body: some View {
        if preview {
            ProcessStopContent(
                preview: true,
                rows: [],
                selectedPIDs: [],
                outcomes: [:],
                lastMessage: nil,
                onToggle: { _ in },
                onStop: { _, _ in },
                onStopSelected: {}
            )
        } else {
            ProcessStopLiveContent(ranking: ranking)
        }
    }
}

@MainActor
private struct ProcessStopLiveContent: View {
    let ranking: ProcessRanking?
    @ObservedObject private var controller = ProcessStopController.shared
    @State private var selectedPIDs: Set<Int> = []
    @State private var pendingStop: PendingStop?

    private struct PendingStop: Identifiable {
        let id = UUID()
        let pids: [Int]
        let request: ProcessTerminationGuard.Request
        let names: [String]
    }

    private var rows: [ProcessRanking.Row] {
        let applications = (ranking?.rows ?? []).filter { RunningApplicationLookup.isApplication(pid: $0.pid) }
        return Array(applications.prefix(ProcessRanking.stopDisplayLimit))
    }

    var body: some View {
        ProcessStopContent(
            preview: false,
            rows: rows,
            selectedPIDs: selectedPIDs,
            outcomes: controller.outcomes,
            lastMessage: controller.lastMessage,
            onToggle: { pid in
                if selectedPIDs.contains(pid) {
                    selectedPIDs.remove(pid)
                } else {
                    selectedPIDs.insert(pid)
                }
            },
            onStop: { row, request in
                pendingStop = PendingStop(
                    pids: [row.pid],
                    request: request,
                    names: [row.name ?? "PID \(row.pid)"]
                )
            },
            onStopSelected: {
                let targets = rows.filter { selectedPIDs.contains($0.pid) }
                guard !targets.isEmpty else { return }
                pendingStop = PendingStop(
                    pids: targets.map(\.pid),
                    request: .terminate,
                    names: targets.map { $0.name ?? "PID \($0.pid)" }
                )
            }
        )
        .onAppear { controller.observe(pids: rows.map(\.pid)) }
        .onChange(of: ranking?.rows) { _, _ in
            controller.observe(pids: rows.map(\.pid))
            selectedPIDs.formIntersection(Set(rows.map(\.pid)))
        }
        .confirmationDialog(
            pendingStop?.request == .forceQuit ? "强制退出进程？" : "停止所选进程？",
            isPresented: Binding(
                get: { pendingStop != nil },
                set: { if !$0 { pendingStop = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingStop
        ) { pending in
            Button(
                pending.request == .forceQuit ? "强制退出" : "请求停止",
                role: .destructive
            ) {
                for pid in pending.pids {
                    _ = controller.stop(pending.request, pid: pid)
                }
                selectedPIDs.subtract(pending.pids)
                pendingStop = nil
            }
            Button("取消", role: .cancel) {
                pendingStop = nil
            }
        } message: { pending in
            if pending.request == .forceQuit {
                Text("将向 \(pending.names.joined(separator: "、")) 发送强制退出信号。\(ProcessTerminationGuard.forceQuitWarning)")
            } else {
                Text("将请求停止 \(pending.names.joined(separator: "、"))；进程身份变化或受保护系统服务会被阻止。")
            }
        }
    }
}

private struct ProcessStopContent: View {
    let preview: Bool
    let rows: [ProcessRanking.Row]
    let selectedPIDs: Set<Int>
    let outcomes: [Int: ProcessStopOutcome]
    let lastMessage: String?
    let onToggle: (Int) -> Void
    let onStop: (ProcessRanking.Row, ProcessTerminationGuard.Request) -> Void
    let onStopSelected: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("停止进程").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                Button("停止所选", action: onStopSelected)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(preview || selectedPIDs.isEmpty)
                    .accessibilityIdentifier("status.processStop.stopSelected")
            }
            Text("仅针对上方进程列表中的前 \(ProcessRanking.stopDisplayLimit) 项应用进程：操作前重新核对 PID、启动时间与可执行路径，身份变化或受保护系统服务会被阻止；强制退出可能丢失未保存工作。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let lastMessage {
                Text(lastMessage)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if rows.isEmpty {
                Text(preview ? "预览模式：不执行真实进程停止。" : "未取得进程榜，暂不能停止进程。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(rows, id: \.pid) { row in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Button {
                            onToggle(row.pid)
                        } label: {
                            Image(systemName: selectedPIDs.contains(row.pid) ? "checkmark.square.fill" : "square")
                        }
                        .buttonStyle(.plain)
                        .disabled(preview)
                        .accessibilityIdentifier("status.processStop.select.\(row.pid)")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.name ?? "PID \(row.pid)")
                                .font(.callout.weight(.medium))
                                .lineLimit(1)
                            Text("PID \(row.pid)")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                            if let outcome = outcomes[row.pid] {
                                Text(outcome.title)
                                    .font(.caption)
                                    .foregroundStyle(outcomeColor(outcome))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: 10)
                        Menu("停止") {
                            Button("请求停止") {
                                onStop(row, .terminate)
                            }
                            Button("强制退出", role: .destructive) {
                                onStop(row, .forceQuit)
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .disabled(preview)
                        .accessibilityIdentifier("status.processStop.menu.\(row.pid)")
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary))
        .accessibilityIdentifier("status.processStop.section")
    }

    private func outcomeColor(_ outcome: ProcessStopOutcome) -> Color {
        switch outcome {
        case .completed: return .green
        case .blocked: return .orange
        case .failed: return .orange
        }
    }
}
