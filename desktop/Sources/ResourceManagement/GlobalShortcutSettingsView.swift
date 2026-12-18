import ResourceCore
import SwiftUI

/// F072 · 全局快捷键配置真实界面。
/// 实时模式可录制组合键、清除、重置与处理冲突，并真实注册 Carbon 全局快捷键。
struct GlobalShortcutSettingsView: View {
    let preview: Bool

    var body: some View {
        if preview {
            GlobalShortcutContent(
                preview: true,
                configuration: ShortcutConfiguration(),
                recordingAction: nil,
                controllerError: nil,
                localMessage: nil,
                onToggleRecord: { _ in },
                onClear: { _ in },
                onResolve: { _ in },
                onResetAll: {}
            )
        } else {
            GlobalShortcutLiveContent()
        }
    }
}

@MainActor
private struct GlobalShortcutLiveContent: View {
    @ObservedObject private var controller = GlobalShortcutController.shared
    @StateObject private var recorder = GlobalShortcutRecorder()
    @State private var localMessage: String?

    var body: some View {
        GlobalShortcutContent(
            preview: false,
            configuration: controller.configuration,
            recordingAction: recorder.recordingAction,
            controllerError: controller.lastError,
            localMessage: localMessage,
            onToggleRecord: { action in
                if recorder.recordingAction == action {
                    recorder.cancel()
                    return
                }
                localMessage = nil
                recorder.begin(for: action) { result in
                    switch result {
                    case .captured(let shortcut):
                        _ = controller.setShortcut(shortcut, for: action)
                    case .invalid:
                        localMessage = "组合键需包含 ⌃/⌥/⌘ 中至少一个修饰键，且键名受支持。"
                    case .cancelled:
                        localMessage = "已取消快捷键录制。"
                    }
                }
            },
            onClear: { action in
                _ = controller.clear(action)
            },
            onResolve: { action in
                _ = controller.resolveConflict(for: action)
            },
            onResetAll: {
                _ = controller.resetAll()
            }
        )
        .onDisappear { recorder.cancel() }
    }
}

private struct GlobalShortcutContent: View {
    let preview: Bool
    let configuration: ShortcutConfiguration
    let recordingAction: GlobalShortcutAction?
    let controllerError: String?
    let localMessage: String?
    let onToggleRecord: (GlobalShortcutAction) -> Void
    let onClear: (GlobalShortcutAction) -> Void
    let onResolve: (GlobalShortcutAction) -> Void
    let onResetAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("全局快捷键").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                Button("重置全部", action: onResetAll)
                    .disabled(preview || configuration.bindings.isEmpty)
                    .accessibilityIdentifier("settings.globalShortcut.resetAll")
            }
            Text("使用系统全局快捷键触发常用工具，组合键需包含 ⌃/⌥/⌘ 中至少一个。设置时按 Esc 取消；风扇降温与外接显示器动作尚未接入，暂不可设置。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(GlobalShortcutAction.allCases, id: \.self) { action in
                row(for: action)
                if action != GlobalShortcutAction.allCases.last {
                    Divider().opacity(0.35)
                }
            }

            if let controllerError {
                Text(controllerError)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.globalShortcut.error")
            }
            if let localMessage {
                Text(localMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.globalShortcut.message")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary))
        .accessibilityIdentifier("settings.globalShortcut.section")
    }

    @ViewBuilder
    private func row(for action: GlobalShortcutAction) -> some View {
        let supported = GlobalShortcutController.supportedActions.contains(action)
        let shortcut = configuration.binding(for: action)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(action.title).font(.body.weight(.medium))
                Spacer(minLength: 10)
                if !supported {
                    Text("动作尚未接入")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(shortcut?.display ?? "未设置")
                        .font(.caption.monospaced())
                        .foregroundStyle(shortcut == nil ? Color.secondary : Color.primary)
                    Button(recordingAction == action ? "按下组合键…" : (shortcut == nil ? "设置" : "修改")) {
                        onToggleRecord(action)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(preview)
                    .accessibilityIdentifier("settings.globalShortcut.set.\(action.rawValue)")
                    Button("清除") {
                        onClear(action)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(preview || shortcut == nil)
                    .accessibilityIdentifier("settings.globalShortcut.clear.\(action.rawValue)")
                }
            }
            let conflicts = supported ? configuration.conflictingActions(for: action) : []
            if !conflicts.isEmpty {
                HStack(spacing: 8) {
                    Text("与 \(conflicts.map(\.title).joined(separator: "、")) 冲突")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer(minLength: 8)
                    Button("清除其他冲突") {
                        onResolve(action)
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    .disabled(preview)
                    .accessibilityIdentifier("settings.globalShortcut.resolve.\(action.rawValue)")
                }
            }
        }
        .padding(.vertical, 4)
    }
}
