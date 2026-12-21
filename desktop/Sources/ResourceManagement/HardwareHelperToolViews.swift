import ResourceCore
import SwiftUI

/// F067 · 风扇调速界面。
struct FanControlToolView: View {
    let preview: Bool

    var body: some View {
        if preview {
            FanControlContent(
                preview: true,
                availability: .available,
                mode: .systemAuto,
                message: nil,
                onRefresh: {},
                onMode: { _ in }
            )
        } else {
            FanControlLiveContent()
        }
    }
}

@MainActor
private struct FanControlLiveContent: View {
    @ObservedObject private var controller = FanControlController.shared

    var body: some View {
        FanControlContent(
            preview: false,
            availability: controller.state.availability,
            mode: controller.state.mode,
            message: controller.lastMessage,
            onRefresh: { controller.refresh() },
            onMode: { _ = controller.setMode($0) }
        )
    }
}

private struct FanControlContent: View {
    let preview: Bool
    let availability: FanControlState.Availability
    let mode: FanControlState.Mode
    let message: String?
    let onRefresh: () -> Void
    let onMode: (FanControlState.Mode) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("风扇调速").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                Button("刷新", action: onRefresh)
                    .controlSize(.small)
                    .disabled(preview)
                    .accessibilityIdentifier("systemTools.fanControl.refresh")
            }
            Text("\(availability.message) · 当前档位：\(mode.title)")
                .font(.callout.weight(.medium))
                .foregroundStyle(availability.isAvailable ? Color.primary : Color.secondary)
                .accessibilityIdentifier("systemTools.fanControl.status")
            HStack(spacing: 8) {
                ForEach(FanControlState.Mode.allCases, id: \.rawValue) { option in
                    Button(option.title) { onMode(option) }
                        .controlSize(.small)
                        .disabled(preview || (!availability.isAvailable && option != .systemAuto))
                        .accessibilityIdentifier("systemTools.fanControl.mode.\(option.rawValue)")
                }
                Button("交回系统") {
                    onMode(.systemAuto)
                }
                .controlSize(.small)
                .disabled(preview)
                .accessibilityIdentifier("systemTools.fanControl.return")
            }
            Text("支持自动、降温、强冷三档；温度不高于 60°C 时自动交回系统；需要受支持风扇与已安装硬件助手，缺失或不支持时只能保持自动。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(message.contains("失败") || message.contains("阻止") ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary))
        .accessibilityIdentifier("systemTools.fanControl.section")
    }
}

/// F068 · 电池充电上限界面。
struct BatteryChargeLimitToolView: View {
    let preview: Bool

    var body: some View {
        if preview {
            BatteryChargeContent(
                preview: true,
                availability: .available,
                mode: .systemDefault,
                limitPercent: 80,
                message: nil,
                onRefresh: {},
                onEnable: {},
                onTemporary: {},
                onComplete: {},
                onRestore: {}
            )
        } else {
            BatteryChargeLiveContent()
        }
    }
}

@MainActor
private struct BatteryChargeLiveContent: View {
    @ObservedObject private var controller = BatteryChargeLimitController.shared

    var body: some View {
        BatteryChargeContent(
            preview: false,
            availability: controller.state.availability,
            mode: controller.state.mode,
            limitPercent: controller.state.limitPercent,
            message: controller.lastMessage,
            onRefresh: { controller.refresh() },
            onEnable: { _ = controller.enableLimit() },
            onTemporary: { _ = controller.startTemporaryFullCharge() },
            onComplete: { _ = controller.completeTemporaryFullCharge() },
            onRestore: { _ = controller.restoreSystemDefault() }
        )
    }
}

private struct BatteryChargeContent: View {
    let preview: Bool
    let availability: BatteryChargeLimitState.Availability
    let mode: BatteryChargeLimitState.Mode
    let limitPercent: Int
    let message: String?
    let onRefresh: () -> Void
    let onEnable: () -> Void
    let onTemporary: () -> Void
    let onComplete: () -> Void
    let onRestore: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("电池充电上限").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                Button("刷新", action: onRefresh)
                    .controlSize(.small)
                    .disabled(preview)
                    .accessibilityIdentifier("systemTools.batteryLimit.refresh")
            }
            Text("\(availability.message) · 当前策略：\(mode.title)（上限 \(limitPercent)%）")
                .font(.callout.weight(.medium))
                .foregroundStyle(availability.isApplicable ? Color.primary : Color.secondary)
                .accessibilityIdentifier("systemTools.batteryLimit.status")
            HStack(spacing: 8) {
                Button("启用 \(limitPercent)% 上限", action: onEnable)
                    .controlSize(.small)
                    .disabled(preview || !availability.isApplicable || mode != .systemDefault)
                    .accessibilityIdentifier("systemTools.batteryLimit.enable")
                Button("临时充满", action: onTemporary)
                    .controlSize(.small)
                    .disabled(preview || !availability.isApplicable || mode != .limitEnabled)
                    .accessibilityIdentifier("systemTools.batteryLimit.temporary")
                Button("充满完成，恢复上限", action: onComplete)
                    .controlSize(.small)
                    .disabled(preview || mode != .temporaryFullCharge)
                    .accessibilityIdentifier("systemTools.batteryLimit.complete")
                Button("恢复系统默认", action: onRestore)
                    .controlSize(.small)
                    .disabled(preview || mode == .systemDefault)
                    .accessibilityIdentifier("systemTools.batteryLimit.restore")
            }
            Text("支持的 MacBook 可在约 80% 暂停充电；临时充满仅在充电上限已启用时可用，充满完成后恢复上限；无内置电池、硬件不支持或未安装硬件助手时不适用。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(message.contains("失败") || message.contains("阻止") ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary))
        .accessibilityIdentifier("systemTools.batteryLimit.section")
    }
}
