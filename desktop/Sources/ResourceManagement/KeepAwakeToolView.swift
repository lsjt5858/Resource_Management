import ResourceCore
import SwiftUI

/// F059 · 保持常亮真实工具界面。
/// 预览模式只显示合成状态，不创建任何电源断言；实时模式通过 IOKit 电源断言阻止空闲息屏与系统空闲睡眠。
struct KeepAwakeToolView: View {
    let preview: Bool

    var body: some View {
        if preview {
            KeepAwakePreviewContent()
        } else {
            KeepAwakeLiveContent()
        }
    }
}

private enum KeepAwakeDurationChoice: Hashable {
    case continuous
    case timed(Int)

    var title: String {
        switch self {
        case .continuous: return "持续保持"
        case .timed(let minutes):
            if minutes == 60 { return "1 小时" }
            if minutes == 120 { return "2 小时" }
            return "\(minutes) 分钟"
        }
    }

    var duration: KeepAwakeSession.Duration {
        switch self {
        case .continuous: return .continuous
        case .timed(let minutes): return .timed(minutes: minutes)
        }
    }

    static let choices: [KeepAwakeDurationChoice] = [
        .timed(15), .timed(30), .timed(60), .timed(120), .continuous
    ]
}

private struct KeepAwakePreviewContent: View {
    var body: some View {
        KeepAwakeContent(
            preview: true,
            state: KeepAwakeSession.State(),
            target: .constant(.both),
            durationChoice: .constant(.timed(30)),
            lastError: nil,
            onToggle: {},
            onSetCoffeeIcon: { _ in }
        )
    }
}

private struct KeepAwakeLiveContent: View {
    @ObservedObject private var controller = KeepAwakeController.shared
    @State private var target: KeepAwakeSession.Target = .both
    @State private var durationChoice: KeepAwakeDurationChoice = .timed(30)

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            KeepAwakeContent(
                preview: false,
                state: controller.state,
                target: $target,
                durationChoice: $durationChoice,
                lastError: controller.lastError,
                now: context.date,
                onToggle: {
                    if controller.state.isActive {
                        controller.stop()
                    } else {
                        _ = controller.start(target: target, duration: durationChoice.duration)
                    }
                },
                onSetCoffeeIcon: { controller.setShowsCoffeeIcon($0) }
            )
        }
    }
}

private struct KeepAwakeContent: View {
    let preview: Bool
    let state: KeepAwakeSession.State
    @Binding var target: KeepAwakeSession.Target
    @Binding var durationChoice: KeepAwakeDurationChoice
    let lastError: String?
    var now: Date = Date()
    let onToggle: () -> Void
    let onSetCoffeeIcon: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("保持常亮").font(.headline)
                if preview { SampleBadge() }
                if state.isCoffeeIconVisible {
                    Label("保持中", systemImage: "cup.and.saucer.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("tools.keepAwake.coffeeIcon")
                }
                Spacer(minLength: 12)
                statusBadge
            }
            Text("使用 macOS 电源断言阻止空闲息屏或系统空闲睡眠，支持定时与低电量/过热暂停恢复；不修改系统电源设置，合盖防睡眠需管理员权限尚未接入。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 12) {
                Picker("保持目标", selection: $target) {
                    ForEach(KeepAwakeSession.Target.allCases, id: \.self) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.menu)
                .disabled(preview || state.isActive)
                .accessibilityIdentifier("tools.keepAwake.target")

                Picker("保持时长", selection: $durationChoice) {
                    ForEach(KeepAwakeDurationChoice.choices, id: \.self) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .pickerStyle(.menu)
                .disabled(preview || state.isActive)
                .accessibilityIdentifier("tools.keepAwake.duration")

                Spacer(minLength: 8)

                Button(state.isActive ? "结束保持常亮" : "开始保持常亮", action: onToggle)
                    .disabled(preview || (!state.isActive && preview))
                    .accessibilityIdentifier("tools.keepAwake.toggle")
            }

            Toggle("显示咖啡杯指示", isOn: Binding(
                get: { state.showsCoffeeIcon },
                set: { onSetCoffeeIcon($0) }
            ))
            .disabled(preview)
            .accessibilityIdentifier("tools.keepAwake.coffeeToggle")

            if let lastError {
                Text(lastError)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("tools.keepAwake.error")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary))
        .accessibilityIdentifier("tools.keepAwake.section")
    }

    private var statusBadge: some View {
        Text(statusText)
            .font(.caption.weight(.medium))
            .foregroundStyle(statusColor)
            .accessibilityIdentifier("tools.keepAwake.status")
    }

    private var statusText: String {
        if !state.isActive { return "未开启" }
        if let reason = state.pausedReason { return "已暂停：\(reason.message)" }
        if let endsAt = state.endsAt {
            let remaining = max(0, Int(endsAt.timeIntervalSince(now).rounded(.up)))
            let minutes = remaining / 60
            let seconds = remaining % 60
            return String(format: "运行中：%@（剩余 %02d:%02d）", state.target?.title ?? "保持", minutes, seconds)
        }
        return "运行中：\(state.target?.title ?? "保持")"
    }

    private var statusColor: Color {
        if !state.isActive { return .secondary }
        return state.isPaused ? .orange : .green
    }
}
