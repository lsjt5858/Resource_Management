import ResourceCore
import SwiftUI

/// F013 · 操作排队与互斥界面。
/// 预览只显示合成队列且禁用按钮；实时模式把真实维护操作送入同一串行队列。
struct OperationQueueView: View {
    let preview: Bool

    var body: some View {
        if preview {
            OperationQueueContent(
                preview: true,
                active: Self.sampleActive,
                waiting: Self.sampleWaiting,
                history: Self.sampleHistory,
                lastMessage: nil,
                onClean: {},
                onOptimize: {},
                onUpdate: {},
                onCancel: { _ in }
            )
        } else {
            OperationQueueLiveContent()
        }
    }

    private static let sampleActive = OperationQueueDisplayItem(
        id: UUID(),
        kind: .clean,
        title: "重建快速查看缓存",
        state: .running
    )

    private static let sampleWaiting = [
        OperationQueueDisplayItem(
            id: UUID(),
            kind: .optimize,
            title: "释放闲置物理内存",
            state: .waiting(position: 1)
        )
    ]

    private static let sampleHistory = [
        OperationQueueDisplayItem(
            id: UUID(),
            kind: .update,
            title: "刷新 Homebrew 更新",
            state: .finished(.completed("可更新 2 项"))
        )
    ]
}

@MainActor
private struct OperationQueueLiveContent: View {
    @ObservedObject private var queue = OperationQueueCenterController.shared

    var body: some View {
        OperationQueueContent(
            preview: false,
            active: queue.active,
            waiting: queue.waiting,
            history: queue.history,
            lastMessage: queue.lastMessage,
            onClean: {
                Task { @MainActor in
                    _ = await queue.enqueue(kind: .clean, title: "重建快速查看缓存") {
                        let outcome = QuickLookCacheRebuildController.shared.run(.thumbnails)
                        switch outcome {
                        case .completed: return .completed("已重建快速查看缓存")
                        case .skipped(let reason): return .skipped(reason)
                        case .failed(let reason): return .failed(reason)
                        }
                    }
                }
            },
            onOptimize: {
                Task { @MainActor in
                    _ = await queue.enqueue(kind: .optimize, title: "释放闲置物理内存") {
                        let outcome = MemoryCleanupController.shared.run()
                        switch outcome {
                        case .completed: return .completed("已释放闲置物理内存")
                        case .notNeeded(let reason): return .skipped(reason)
                        case .skipped(let reason): return .skipped(reason)
                        case .failed(let reason): return .failed(reason)
                        }
                    }
                }
            },
            onUpdate: {
                Task { @MainActor in
                    _ = await queue.enqueue(kind: .update, title: "刷新 Homebrew 更新") {
                        let controller = CommandLineUpdateController.shared
                        await controller.refresh()
                        if let message = controller.lastMessage {
                            if message.contains("失败") || message.contains("未找到") {
                                return .failed(message)
                            }
                            return .skipped(message)
                        }
                        return .completed("可更新 \(controller.items.count) 项")
                    }
                }
            },
            onCancel: { id in
                Task { @MainActor in
                    _ = await queue.cancelWaiting(id)
                }
            }
        )
    }
}

private struct OperationQueueContent: View {
    let preview: Bool
    let active: OperationQueueDisplayItem?
    let waiting: [OperationQueueDisplayItem]
    let history: [OperationQueueDisplayItem]
    let lastMessage: String?
    let onClean: () -> Void
    let onOptimize: () -> Void
    let onUpdate: () -> Void
    let onCancel: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("操作排队与互斥").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
            }
            Text("同一时刻只执行一个独占操作；清理、优化、更新与卸载执行同时请求时按到达顺序排队，并提示当前操作结束后自动开始；排队项可取消，运行中的操作不可取消。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("清理 · 重建快速查看缓存", action: onClean)
                    .disabled(preview)
                    .accessibilityIdentifier("maintenance.operationQueue.clean")
                Button("优化 · 释放闲置物理内存", action: onOptimize)
                    .disabled(preview)
                    .accessibilityIdentifier("maintenance.operationQueue.optimize")
                Button("更新 · 刷新 Homebrew 更新", action: onUpdate)
                    .disabled(preview)
                    .accessibilityIdentifier("maintenance.operationQueue.update")
            }
            if let lastMessage {
                Text(lastMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("maintenance.operationQueue.message")
            }
            if let active {
                itemRow(active, prefix: "运行中")
            } else {
                Text("当前没有运行中的操作。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if !waiting.isEmpty {
                Text("排队中（\(waiting.count)）").font(.caption.weight(.semibold))
                ForEach(waiting) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        itemText(item, prefix: "排队")
                        Spacer(minLength: 8)
                        Button("取消排队") { onCancel(item.id) }
                            .controlSize(.small)
                            .disabled(preview)
                            .accessibilityIdentifier("maintenance.operationQueue.cancel.\(item.id.uuidString)")
                    }
                }
            }
            if !history.isEmpty {
                Text("最近结果").font(.caption.weight(.semibold))
                ForEach(history.reversed()) { item in
                    itemText(item, prefix: nil)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary))
        .accessibilityIdentifier("maintenance.operationQueue.section")
    }

    private func itemRow(_ item: OperationQueueDisplayItem, prefix: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            itemText(item, prefix: prefix)
            Spacer(minLength: 8)
            ProgressView().controlSize(.small)
        }
    }

    private func itemText(_ item: OperationQueueDisplayItem, prefix: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if let prefix {
                    Text(prefix).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                Text(item.kind.label).font(.caption).foregroundStyle(.secondary)
                Text(item.title).font(.callout.weight(.medium))
            }
            switch item.state {
            case .running:
                Text("正在执行").font(.caption).foregroundStyle(.secondary)
            case .waiting(let position):
                Text("第 \(position) 位 · 当前操作结束后自动开始").font(.caption).foregroundStyle(.secondary)
            case .finished(let outcome):
                Text(outcome.title).font(.caption).foregroundStyle(outcomeColor(outcome))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func outcomeColor(_ outcome: OperationQueueOutcome) -> Color {
        switch outcome {
        case .completed: return .green
        case .skipped: return .secondary
        case .failed: return .orange
        }
    }
}
