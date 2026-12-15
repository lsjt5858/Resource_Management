import ResourceCore
import SwiftUI

struct AIDataInventoryPage: View {
    let preview: Bool
    @Binding var pickedFolder: URL?
    let onChoose: () -> Void
    @State private var selected: URL?
    @State private var result: [AIDataInventory.Item]?
    @State private var feedback: String?
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("AI 工具数据盘点").font(.title2.bold())
                Text("选择主目录或已支持的工具数据目录。只读统计文件逻辑大小，不读取会话正文，不判断能否清理，也不删除任何数据。")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("选择目录并盘点…", action: onChoose).disabled(preview || job != nil)
                        .accessibilityIdentifier("ai.inventory.choose")
                    if job != nil {
                        ProgressView().controlSize(.small)
                        Button("取消盘点") { stop() }
                    } else if let selected {
                        Button("重新盘点") { scan(selected) }.disabled(preview)
                    }
                }
                if let selected {
                    Text(selected.path).font(.caption.monospaced()).textSelection(.enabled)
                }
                if let feedback { Text(feedback).foregroundStyle(.secondary) }
                if let result {
                    if result.isEmpty {
                        Text("在所选目录中未发现支持的固定路径；这不代表本机没有 AI 数据。")
                    } else {
                        ForEach(Array(Set(result.map(\.tool))).sorted(), id: \.self) { tool in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(tool).font(.headline)
                                ForEach(result.filter { $0.tool == tool }) { item in
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Text(item.category.rawValue).font(.subheadline)
                                            Spacer()
                                            Text(sizeLabel(item)).monospacedDigit()
                                        }
                                        Text(item.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                                        if let reason = item.reason { Text(reason).font(.caption).foregroundStyle(.secondary) }
                                    }
                                }
                            }
                            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
            .frame(maxWidth: 720, alignment: .leading).padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: pickedFolder) { _, url in
            guard let url else { return }
            pickedFolder = nil
            scan(url)
        }
        .onDisappear { if job != nil { stop() } }
    }

    private func sizeLabel(_ item: AIDataInventory.Item) -> String {
        guard let bytes = item.logicalBytes else { return "未知" }
        return (item.state == .partial ? "至少 " : "") + DashboardFormat.bytes(bytes)
    }

    private func scan(_ url: URL) {
        let ticket = UUID()
        generation = ticket
        selected = url
        result = nil
        feedback = nil
        job = Task { @MainActor in
            defer { if generation == ticket { job = nil } }
            do {
                let items = try await AIDataInventory.scan(url)
                guard generation == ticket, !Task.isCancelled else { return }
                result = items
            } catch is CancellationError {
                if generation == ticket { feedback = "已取消盘点。" }
            } catch {
                if generation == ticket { feedback = error.localizedDescription }
            }
        }
    }

    private func stop() {
        generation = UUID()
        job?.cancel()
        job = nil
        feedback = "已取消盘点。"
    }
}
