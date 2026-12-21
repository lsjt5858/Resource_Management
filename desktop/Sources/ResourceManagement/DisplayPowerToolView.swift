import SwiftUI

/// F064 · 外接或内建屏幕开关界面。
struct DisplayPowerToolView: View {
    let preview: Bool

    var body: some View {
        if preview {
            DisplayPowerContent(
                preview: true,
                displays: Self.sampleDisplays,
                states: [1: true, 2: true],
                message: nil,
                onRefresh: {},
                onRestoreAll: {},
                onToggle: { _, _ in }
            )
        } else {
            DisplayPowerLiveContent()
        }
    }

    private static let sampleDisplays = [
        DisplayPowerDisplay(id: 1, name: "内建显示器", isBuiltin: true, isMain: true),
        DisplayPowerDisplay(id: 2, name: "外接显示器 1", isBuiltin: false, isMain: false)
    ]
}

@MainActor
private struct DisplayPowerLiveContent: View {
    @ObservedObject private var controller = DisplayPowerController.shared
    @State private var pendingOff: DisplayPowerDisplay?

    var body: some View {
        DisplayPowerContent(
            preview: false,
            displays: controller.displays,
            states: controller.states,
            message: controller.lastMessage,
            onRefresh: { controller.refresh() },
            onRestoreAll: { controller.restoreAll() },
            onToggle: { display, on in
                if on {
                    _ = controller.setPower(displayID: display.id, on: true)
                } else {
                    pendingOff = display
                }
            }
        )
        .confirmationDialog(
            "关闭 \(pendingOff?.name ?? "显示器")？",
            isPresented: Binding(
                get: { pendingOff != nil },
                set: { if !$0 { pendingOff = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("关闭屏幕输出", role: .destructive) {
                guard let display = pendingOff else { return }
                _ = controller.setPower(displayID: display.id, on: false)
                pendingOff = nil
            }
            Button("取消", role: .cancel) { pendingOff = nil }
        } message: {
            Text("会捕获并黑屏该显示器但不断开供电与连接；至少保留一个开启的屏幕，可随时重新开启。")
        }
    }
}

private struct DisplayPowerContent: View {
    let preview: Bool
    let displays: [DisplayPowerDisplay]
    let states: [UInt32: Bool]
    let message: String?
    let onRefresh: () -> Void
    let onRestoreAll: () -> Void
    let onToggle: (DisplayPowerDisplay, Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("屏幕开关").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                Button("刷新显示器", action: onRefresh)
                    .controlSize(.small)
                    .disabled(preview)
                    .accessibilityIdentifier("systemTools.displayPower.refresh")
                Button("恢复全部屏幕", action: onRestoreAll)
                    .controlSize(.small)
                    .disabled(preview || displays.isEmpty)
                    .accessibilityIdentifier("systemTools.displayPower.restoreAll")
            }
            Text("关闭屏幕输出使用 CoreGraphics 捕获显示器，保持供电与连接；至少保留一个开启的屏幕；不修改显示器排列或断开连接。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if displays.isEmpty {
                Text(preview ? "预览样例：不读取本机显示器。" : "尚未读取显示器。点击「刷新显示器」查看在线屏幕。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(displays) { display in
                    let on = states[display.id] ?? true
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(display.name).font(.callout.weight(.medium))
                            Text("\(display.isBuiltin ? "内建" : "外接")\(display.isMain ? " · 主显示器" : "") · \(on ? "开启" : "已关闭")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Button(on ? "关闭" : "重新开启") {
                            onToggle(display, !on)
                        }
                        .controlSize(.small)
                        .disabled(preview)
                        .accessibilityIdentifier("systemTools.displayPower.toggle.\(display.id)")
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.background.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
                }
            }
            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(message.contains("失败") || message.contains("阻止") ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("systemTools.displayPower.message")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary))
        .accessibilityIdentifier("systemTools.displayPower.section")
    }
}
