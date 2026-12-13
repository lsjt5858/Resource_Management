import ResourceCore
import SwiftUI

/// Embed only while the Tools panel is visible. Each appearance with fresh
/// state takes one snapshot; later reads require the Refresh button.
struct MountedVolumesF061View: View {
    let preview: Bool
    @State private var snapshot: MountedVolumesF061.Snapshot?
    @State private var reading = true
    @State private var revision = 0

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
            Text("此处只查看系统报告的可弹出卷。")
                .font(.caption)
                .foregroundStyle(.secondary)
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
