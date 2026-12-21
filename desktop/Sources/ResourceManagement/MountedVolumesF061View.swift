import ResourceCore
import SwiftUI

/// Embed only while the Tools panel is visible. Each appearance with fresh
/// state takes one snapshot; later reads require the Refresh button.
struct MountedVolumesF061View: View {
    let preview: Bool
    @ObservedObject private var ejectController = VolumeEjectController.shared
    @State private var snapshot: MountedVolumesF061.Snapshot?
    @State private var reading = true
    @State private var revision = 0
    @State private var pendingVolume: MountedVolumesF061.Volume?
    @State private var ejectMessage: String?

    init(preview: Bool) {
        self.preview = preview
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("已挂载的可弹出卷").font(.headline)
                Spacer(minLength: 12)
                Button("刷新") { reading = true; revision += 1 }
                    .disabled(preview || reading)
                    .accessibilityIdentifier("tools.mountedVolumes.refresh")
            }
            Text("只处理系统报告的可弹出外盘与磁盘镜像；弹出前需确认，占用时不会强制卸载。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let ejectMessage {
                Text(ejectMessage)
                    .font(.caption)
                    .foregroundStyle(ejectMessage.contains("失败") || ejectMessage.contains("阻止") ? Color.orange : Color.secondary)
                    .accessibilityIdentifier("tools.mountedVolumes.message")
            }
            if preview {
                message("预览不读取本机挂载卷。")
            } else if let snapshot {
                switch snapshot {
                case .available(let volumes) where volumes.isEmpty:
                    message("未发现已挂载的本地可弹出卷。")
                case .available(let volumes):
                    rows(volumes)
                case .partial(let volumes):
                    message("部分挂载卷无法核验，仅显示已确认的项目。")
                    rows(volumes)
                case .unavailable:
                    message("无法核验已挂载的可弹出卷。请点「刷新」重试。")
                }
            } else if reading {
                ProgressView("正在读取挂载卷…").controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: revision) {
            guard !preview, reading else { return }
            let result = await Task.detached(priority: .utility) { MountedVolumesF061.read() }.value
            guard !Task.isCancelled else { return }
            snapshot = result
            reading = false
        }
        .confirmationDialog(
            "弹出 \(pendingVolume?.name ?? "卷")？",
            isPresented: Binding(
                get: { pendingVolume != nil },
                set: { if !$0 { pendingVolume = nil } }
            ),
            titleVisibility: .visible, presenting: pendingVolume
        ) { volume in
            Button("弹出", role: .destructive) {
                Task {
                    let outcome = await ejectController.eject(volume, confirmed: true)
                    ejectMessage = outcome.title
                    pendingVolume = nil
                    if case .ejected = outcome { reading = true; revision += 1 }
                }
            }
            Button("取消", role: .cancel) { pendingVolume = nil }
        } message: { _ in
            Text("将卸载此设备上的所有卷并弹出整台设备。请先保存各卷上的文件；设备已更换或卷被占用时不会强制弹出。")
        }
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
    }

    private func rows(_ volumes: [MountedVolumesF061.Volume]) -> some View {
        ForEach(volumes, id: \.mountPath) { volume in
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(volume.name).font(.callout.weight(.medium))
                    Spacer(minLength: 12)
                    Text(Self.label(for: volume.kind))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("弹出…") { pendingVolume = volume }
                        .controlSize(.small)
                        .disabled(preview || volume.mediaID == nil || volume.kind == .unclassified)
                        .accessibilityIdentifier("tools.mountedVolumes.eject.\(volume.mountPath)")
                }
                Text(volume.mountPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private static func label(for kind: MountedVolumesF061.Volume.Kind) -> String {
        switch kind {
        case .externalDevice: "外部设备"
        case .diskImage: "磁盘镜像"
        case .unclassified: "类型未确认"
        }
    }
}
