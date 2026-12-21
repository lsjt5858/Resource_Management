import SwiftUI

struct StatusNotificationSettingsF070: View {
    let coordinator: StatusNotificationCoordinatorF070
    @State private var pending: Set<StatusNotificationF070.Kind> = []
    @State private var revision = 0
    @State private var authorizationFailed: Set<StatusNotificationF070.Kind> = []

    var body: some View {
        let _ = revision
        VStack(alignment: .leading, spacing: 8) {
            Text("系统通知").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            toggle(.disk, "启动卷空间不足")
            toggle(.accessories, "蓝牙配件电量低")
        }
    }

    private func toggle(_ kind: StatusNotificationF070.Kind, _ title: String) -> some View {
        VStack(alignment: .leading) {
            Toggle(title, isOn: Binding(get: { coordinator.enabled(kind) }, set: { enabled in
                guard pending.insert(kind).inserted else { return }
                Task {
                    let succeeded = await coordinator.setEnabled(kind, enabled)
                    if succeeded { authorizationFailed.remove(kind) } else { authorizationFailed.insert(kind) }
                    if coordinator === StatusNoticePolling.shared.coordinator { StatusNoticePolling.shared.startIfNeeded() }
                    pending.remove(kind)
                    revision &+= 1
                }
            }))
            .disabled(pending.contains(kind))
            if authorizationFailed.contains(kind) {
                Text("未取得系统通知授权，通知仍关闭。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
