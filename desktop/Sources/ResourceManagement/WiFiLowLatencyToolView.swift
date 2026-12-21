import SwiftUI

/// F066 · Wi-Fi 低延迟模式界面。
/// 预览只显示合成状态且禁用按钮；实时模式需确认后通过系统命令切换 awdl0。
struct WiFiLowLatencyToolView: View {
    let preview: Bool

    var body: some View {
        if preview {
            WiFiLowLatencyContent(
                preview: true,
                isEnabled: false,
                isKnown: true,
                message: nil,
                onRefresh: {},
                onToggle: { _ in }
            )
        } else {
            WiFiLowLatencyLiveContent()
        }
    }
}

@MainActor
private struct WiFiLowLatencyLiveContent: View {
    @ObservedObject private var controller = WiFiLowLatencyController.shared
    @State private var pending: Bool?
    @State private var notice: String?

    var body: some View {
        WiFiLowLatencyContent(
            preview: false,
            isEnabled: controller.isEnabled,
            isKnown: controller.isKnown,
            message: notice ?? controller.lastMessage,
            onRefresh: {
                controller.refresh()
                notice = nil
            },
            onToggle: { enabled in
                pending = enabled
            }
        )
        .confirmationDialog(
            pending == true ? "开启 Wi-Fi 低延迟模式？" : "关闭 Wi-Fi 低延迟模式？",
            isPresented: Binding(
                get: { pending != nil },
                set: { if !$0 { pending = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(pending == true ? "开启（需要管理员授权）" : "关闭并恢复", role: pending == true ? .destructive : nil) {
                guard let enabled = pending else { return }
                let outcome = controller.setEnabled(enabled, confirmed: true)
                notice = outcome == .completed ? nil : outcome.title
                pending = nil
            }
            Button("取消", role: .cancel) { pending = nil }
        } message: {
            Text(pending == true
                 ? "会暂时让无线直连功能让路，AirDrop、iPhone 镜像、AirPlay 与接力可能受影响；需要管理员授权，可随时关闭恢复。"
                 : "会恢复无线直连功能，AirDrop、iPhone 镜像、AirPlay 与接力恢复可用。")
        }
    }
}

private struct WiFiLowLatencyContent: View {
    let preview: Bool
    let isEnabled: Bool
    let isKnown: Bool
    let message: String?
    let onRefresh: () -> Void
    let onToggle: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Wi-Fi 低延迟模式").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                Button("刷新状态", action: onRefresh)
                    .controlSize(.small)
                    .disabled(preview)
                    .accessibilityIdentifier("systemTools.wifiLowLatency.refresh")
                Button(isEnabled ? "关闭并恢复" : "开启低延迟") {
                    onToggle(!isEnabled)
                }
                .controlSize(.small)
                .disabled(preview)
                .accessibilityIdentifier("systemTools.wifiLowLatency.toggle")
            }
            Text(isKnown ? (isEnabled ? "当前状态：已开启（awdl0 已关闭）" : "当前状态：已关闭（awdl0 正常）") : "当前状态：未取得（请刷新或系统不支持 awdl0）")
                .font(.callout.weight(.medium))
                .foregroundStyle(isKnown ? Color.primary : Color.secondary)
                .accessibilityIdentifier("systemTools.wifiLowLatency.status")
            Text("暂时让无线直连功能让路；AirDrop、iPhone 镜像、AirPlay 和接力可能受影响，可关闭恢复；开启需要管理员授权，不修改 Wi-Fi 密码或网络配置。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("systemTools.wifiLowLatency.message")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary))
        .accessibilityIdentifier("systemTools.wifiLowLatency.section")
    }
}
