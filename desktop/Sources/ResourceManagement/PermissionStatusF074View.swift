import ApplicationServices
import SwiftUI

enum PermissionScopeF074: String, CaseIterable {
    case accessibility, fullDiskAccess, finderAutomation, appManagement, administrator

    var title: String {
        switch self {
        case .accessibility: "辅助功能"
        case .fullDiskAccess: "完全磁盘访问"
        case .finderAutomation: "Finder 自动化"
        case .appManagement: "App 管理"
        case .administrator: "管理员权限"
        }
    }

    var guidance: String {
        switch self {
        case .accessibility:
            "此项仅表示当前进程的辅助功能信任状态。可在「系统设置 → 隐私与安全性 → 辅助功能」查看。"
        case .fullDiskAccess:
            "受保护的位置可能未计入扫描结果。可在「系统设置 → 隐私与安全性 → 完全磁盘访问」查看。"
        case .finderAutomation:
            "本页不向 Finder 发送自动化事件。若系统已有记录，可在「系统设置 → 隐私与安全性 → 自动化」查看。"
        case .appManagement:
            "本应用不更新或删除其他 App。可在「系统设置 → 隐私与安全性 → App 管理」查看。"
        case .administrator:
            "管理员授权与具体操作有关。本应用不请求管理员授权，也不检查账户角色。"
        }
    }
}

enum PermissionEvidenceF074 {
    case trusted, notTrusted, unverified

    var label: String {
        switch self {
        case .trusted: "当前进程已获信任"
        case .notTrusted: "当前进程未获信任"
        case .unverified: "未核验"
        }
    }
}

struct PermissionStatusF074 {
    private let accessibilityTrusted: Bool?

    init(accessibilityTrusted: Bool? = nil) {
        self.accessibilityTrusted = accessibilityTrusted
    }

    // The no-argument API only reports trust; it has no option to prompt.
    static func read(preview: Bool, accessibilityTrust: () -> Bool = { AXIsProcessTrusted() }) -> Self {
        .init(accessibilityTrusted: preview ? false : accessibilityTrust())
    }

    func evidence(for scope: PermissionScopeF074) -> PermissionEvidenceF074 {
        guard scope == .accessibility, let accessibilityTrusted else { return .unverified }
        return accessibilityTrusted ? .trusted : .notTrusted
    }
}

/// Embeddable section for 通用 preferences; it owns neither settings nor navigation.
struct PermissionStatusF074View: View {
    let preview: Bool
    @State private var liveStatus = PermissionStatusF074()

    private var status: PermissionStatusF074 {
        preview ? .read(preview: true) : liveStatus
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("系统权限")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                if preview { SampleBadge() }
                Spacer()
                Button("重新检查辅助功能", action: refresh)
                    .controlSize(.small)
                    .disabled(preview)
                    .accessibilityIdentifier("permissionsF074.refresh")
            }
            Text("只读检查辅助功能。其他权限未核验，状态不代表已授予或已拒绝。")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(PermissionScopeF074.allCases, id: \.self) { scope in
                Divider()
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(scope.title).font(.body.weight(.medium))
                        Spacer()
                        Text(status.evidence(for: scope).label)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    Text(scope.guidance).font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("permissionsF074.\(scope.rawValue)")
            }
        }
        .onAppear(perform: refresh)
    }

    private func refresh() {
        guard !preview else { return }
        liveStatus = .read(preview: false)
    }
}
