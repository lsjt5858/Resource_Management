import ResourceCore
import SwiftUI

/// F069 · 摄像头与麦克风提醒真实界面。
/// 预览只使用合成状态；实时模式按需开启监测，真实查询设备占用并保存按 App 静音偏好。
struct PrivacyAlertToolView: View {
    let preview: Bool

    var body: some View {
        if preview {
            PrivacyAlertContent(
                preview: true,
                isMonitoring: true,
                systemNotificationsEnabled: false,
                snapshot: Self.sampleSnapshot,
                preferences: Self.samplePreferences,
                recentAlerts: Self.sampleAlerts,
                onToggleSystemNotifications: {},
                onToggleMonitoring: {},
                onMute: { _, _ in },
                onRestore: { _, _ in },
                onRestoreAll: { _ in },
                onClearAlerts: {}
            )
        } else {
            PrivacyAlertLiveContent()
        }
    }

    private static let sampleSnapshot = PrivacyUsageSnapshot(
        microphoneApps: [
            PrivacyActiveApp(bundleID: "com.example.meeting", name: "示例会议", pid: 1001)
        ],
        cameraInUse: false,
        cameraKnown: true,
        microphoneKnown: true
    )
    private static var samplePreferences: PrivacyAlertPreferences.Preferences {
        var preferences = PrivacyAlertPreferences.Preferences()
        _ = preferences.mute(bundleID: "com.example.recorder", device: .microphone)
        return preferences
    }
    private static let sampleAlerts = [
        PrivacyAlertEvent(kind: .microphone, appName: "示例会议", bundleID: "com.example.meeting")
    ]
}

@MainActor
private struct PrivacyAlertLiveContent: View {
    @ObservedObject private var controller = PrivacyAlertController.shared

    var body: some View {
        PrivacyAlertContent(
            preview: false,
            isMonitoring: controller.isMonitoring,
            systemNotificationsEnabled: controller.systemNotificationsEnabled,
            snapshot: controller.snapshot,
            preferences: controller.preferences,
            recentAlerts: controller.recentAlerts,
            onToggleSystemNotifications: {
                Task { _ = await controller.setSystemNotificationsEnabled(!controller.systemNotificationsEnabled) }
            },
            onToggleMonitoring: {
                if controller.isMonitoring {
                    Task { _ = await controller.setSystemNotificationsEnabled(false); controller.stopMonitoring() }
                } else {
                    controller.startMonitoring()
                }
            },
            onMute: { bundleID, device in
                _ = controller.mute(bundleID: bundleID, device: device)
            },
            onRestore: { bundleID, device in
                _ = controller.restore(bundleID: bundleID, device: device)
            },
            onRestoreAll: { device in
                controller.restoreAll(device: device)
            },
            onClearAlerts: {
                controller.clearAlerts()
            }
        )
        .onDisappear { controller.leaveTool() }
        if let message = controller.notificationMessage { Text(message).font(.caption).foregroundStyle(.orange) }
        Text("开启系统通知后，应用运行期间会继续监测；停止监测会同时关闭通知。")
            .font(.caption).foregroundStyle(.secondary)
    }
}

private struct PrivacyAlertContent: View {
    let preview: Bool
    let isMonitoring: Bool
    let systemNotificationsEnabled: Bool
    let snapshot: PrivacyUsageSnapshot
    let preferences: PrivacyAlertPreferences.Preferences
    let recentAlerts: [PrivacyAlertEvent]
    let onToggleSystemNotifications: () -> Void
    let onToggleMonitoring: () -> Void
    let onMute: (String, PrivacyAlertPreferences.Device) -> Void
    let onRestore: (String, PrivacyAlertPreferences.Device) -> Void
    let onRestoreAll: (PrivacyAlertPreferences.Device) -> Void
    let onClearAlerts: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("摄像头与麦克风提醒").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                Button(isMonitoring ? "停止监测" : "开启设备监测", action: onToggleMonitoring)
                    .disabled(preview)
                    .accessibilityIdentifier("tools.privacy.toggle")
            }
            Text("监测只读取设备占用状态与麦克风使用应用，不录取或保存音视频；提醒显示在下方。摄像头暂无法识别使用应用，只提示设备占用。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("同时发送系统通知", isOn: Binding(
                get: { systemNotificationsEnabled },
                set: { _ in onToggleSystemNotifications() }
            ))
            .disabled(preview)
            .accessibilityIdentifier("tools.privacy.systemNotifications")

            HStack(spacing: 16) {
                statusLabel("摄像头", value: cameraStatus, active: snapshot.cameraInUse)
                statusLabel(
                    "麦克风",
                    value: microphoneStatus,
                    active: snapshot.microphoneKnown && !snapshot.microphoneApps.isEmpty
                )
                if isMonitoring {
                    Text("监测中")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            }

            if snapshot.microphoneApps.isEmpty {
                Text("当前没有检测到正在使用麦克风的应用。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("正在使用麦克风").font(.caption.weight(.medium))
                    ForEach(snapshot.microphoneApps) { app in
                        HStack(spacing: 8) {
                            Text(app.name).font(.caption)
                            Text(app.bundleID).font(.caption2).foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            if preferences.isMuted(bundleID: app.bundleID, device: .microphone) {
                                Text("提醒已关闭").font(.caption).foregroundStyle(.secondary)
                                Button("恢复提醒") {
                                    onRestore(app.bundleID, .microphone)
                                }
                                .buttonStyle(.link)
                                .font(.caption)
                                .disabled(preview)
                            } else {
                                Button("关闭该应用提醒") {
                                    onMute(app.bundleID, .microphone)
                                }
                                .buttonStyle(.link)
                                .font(.caption)
                                .disabled(preview)
                            }
                        }
                    }
                }
            }

            let muted = preferences.mutedBundleIDs(for: .microphone)
            if !muted.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("已关闭麦克风提醒").font(.caption.weight(.medium))
                        Spacer(minLength: 8)
                        Button("全部恢复") { onRestoreAll(.microphone) }
                            .buttonStyle(.link)
                            .font(.caption)
                            .disabled(preview)
                    }
                    ForEach(muted, id: \.self) { bundleID in
                        HStack(spacing: 8) {
                            Text(bundleID).font(.caption2).foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            Button("恢复提醒") { onRestore(bundleID, .microphone) }
                                .buttonStyle(.link)
                                .font(.caption)
                                .disabled(preview)
                        }
                    }
                }
            }

            if !recentAlerts.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("最近提醒").font(.caption.weight(.medium))
                        Spacer(minLength: 8)
                        Button("清除提醒") { onClearAlerts() }
                            .buttonStyle(.link)
                            .font(.caption)
                            .disabled(preview)
                    }
                    ForEach(recentAlerts.prefix(5)) { alert in
                        Text(alertText(alert))
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary))
        .accessibilityIdentifier("tools.privacy.section")
    }

    private var cameraStatus: String {
        guard snapshot.cameraKnown else { return "无法核验" }
        return snapshot.cameraInUse ? "正在使用" : "未使用"
    }

    private var microphoneStatus: String {
        guard snapshot.microphoneKnown else { return "无法核验" }
        return snapshot.microphoneApps.isEmpty ? "未使用" : "正在使用"
    }

    private func statusLabel(_ title: String, value: String, active: Bool) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.caption.weight(.medium))
            Text(value)
                .font(.caption)
                .foregroundStyle(active ? Color.orange : Color.secondary)
        }
    }

    private func alertText(_ alert: PrivacyAlertEvent) -> String {
        switch alert.kind {
        case .microphone:
            return "检测到 \(alert.appName) 正在使用麦克风"
        case .camera:
            return "检测到摄像头正在被使用"
        }
    }
}
