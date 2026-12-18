import ResourceCore
import SwiftUI

/// F060 · 清洁屏幕真实工具界面。
/// 预览模式只显示合成状态，不创建覆盖窗口或事件拦截；实时模式在每块屏幕创建黑屏窗口。
struct CleanScreenToolView: View {
    let preview: Bool

    var body: some View {
        if preview {
            CleanScreenPreviewContent()
        } else {
            CleanScreenLiveContent()
        }
    }
}

private enum CleanScreenDurationChoice: Hashable {
    case manual
    case timed(Int)

    var title: String {
        switch self {
        case .manual: return "手动退出"
        case .timed(let seconds):
            if seconds % 60 == 0 { return "\(seconds / 60) 分钟" }
            return "\(seconds) 秒"
        }
    }

    var seconds: Int? {
        switch self {
        case .manual: return nil
        case .timed(let seconds): return seconds
        }
    }

    static let choices: [CleanScreenDurationChoice] = [
        .timed(300), .timed(600), .timed(900), .manual
    ]
}

private struct CleanScreenPreviewContent: View {
    var body: some View {
        CleanScreenContent(
            preview: true,
            state: CleanScreenSession.State(permission: .unknown),
            isBlockingSpecialKeys: false,
            durationChoice: .constant(.timed(600)),
            lastError: nil,
            onToggle: {},
            onRefreshPermission: {}
        )
    }
}

private struct CleanScreenLiveContent: View {
    @ObservedObject private var controller = CleanScreenController.shared
    @State private var durationChoice: CleanScreenDurationChoice = .timed(600)

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            CleanScreenContent(
                preview: false,
                state: controller.state,
                isBlockingSpecialKeys: controller.isBlockingSpecialKeys,
                durationChoice: $durationChoice,
                lastError: controller.lastError,
                now: context.date,
                onToggle: {
                    if controller.state.isActive {
                        controller.exit()
                    } else {
                        _ = controller.start(durationSeconds: durationChoice.seconds)
                    }
                },
                onRefreshPermission: {
                    controller.refreshPermission()
                }
            )
        }
    }
}

private struct CleanScreenContent: View {
    let preview: Bool
    let state: CleanScreenSession.State
    let isBlockingSpecialKeys: Bool
    @Binding var durationChoice: CleanScreenDurationChoice
    let lastError: String?
    var now: Date = Date()
    let onToggle: () -> Void
    let onRefreshPermission: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("清洁屏幕").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                Text(statusText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(state.isActive ? Color.green : Color.secondary)
                    .accessibilityIdentifier("tools.cleanScreen.status")
            }
            Text("进入全屏黑屏擦拭模式：按 Esc、点击退出按钮或定时到达自动退出；拦截亮度、音量等特殊键需要辅助功能权限，不代表垃圾清理。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 12) {
                Picker("退出方式", selection: $durationChoice) {
                    ForEach(CleanScreenDurationChoice.choices, id: \.self) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .pickerStyle(.menu)
                .disabled(preview || state.isActive)
                .accessibilityIdentifier("tools.cleanScreen.duration")

                Spacer(minLength: 8)

                Button(state.isActive ? "退出清洁屏幕" : "开始清洁屏幕", action: onToggle)
                    .disabled(preview)
                    .accessibilityIdentifier("tools.cleanScreen.toggle")
            }

            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(permissionSummary)
                    .font(.caption)
                    .foregroundStyle(state.permission == .granted ? Color.secondary : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if !preview {
                    Button("刷新权限", action: onRefreshPermission)
                        .buttonStyle(.link)
                        .font(.caption)
                        .accessibilityIdentifier("tools.cleanScreen.refreshPermission")
                }
            }

            if let lastError {
                Text(lastError)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("tools.cleanScreen.error")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary))
        .accessibilityIdentifier("tools.cleanScreen.section")
    }

    private var statusText: String {
        guard state.isActive else { return "未开启" }
        if let endsAt = state.endsAt {
            let remaining = max(0, Int(endsAt.timeIntervalSince(now).rounded(.up)))
            return String(format: "清洁中（剩余 %02d:%02d）", remaining / 60, remaining % 60)
        }
        return "清洁中（手动退出）"
    }

    private var permissionSummary: String {
        let base: String
        switch state.permission {
        case .granted: base = CleanScreenSession.Permission.granted.title
        case .denied: base = CleanScreenSession.Permission.denied.title
        case .unknown: base = CleanScreenSession.Permission.unknown.title
        }
        let blocking = isBlockingSpecialKeys ? "特殊键拦截：已开启" : "特殊键拦截：未开启（需辅助功能权限）"
        return "\(base) · \(blocking)"
    }
}
