import ResourceCore
import SwiftUI

/// Dropdown opened from the logo button (reference 02). Entries without a
/// dedicated route are disabled system commands: this pass never registers a
/// real menu-bar agent, brightness/screen/display/fan action, license flow or
/// a third-party updater.
struct MainMenuDropdown: View {
    let navigate: (DesktopPage) -> Void

    private struct Entry: Identifiable {
        let id = UUID()
        let title: String
        let icon: String
        let route: DesktopPage?
        let dividerBefore: Bool
    }

    private let entries: [Entry] = [
        Entry(title: "保持常亮", icon: "lamp", route: nil, dividerBefore: false),
        Entry(title: "清洁屏幕", icon: "sparkles", route: nil, dividerBefore: false),
        Entry(title: "关闭外屏", icon: "display", route: nil, dividerBefore: false),
        Entry(title: "风扇降温", icon: "fan", route: nil, dividerBefore: false),
        Entry(title: "隐藏桌面", icon: "desktopcomputer", route: nil, dividerBefore: false),
        Entry(title: "网络与测速", icon: "network", route: .network, dividerBefore: true),
        Entry(title: "AI 工具清理", icon: "cpu", route: .ai, dividerBefore: false),
        Entry(title: "运行诊断", icon: "stethoscope", route: .diagnostics, dividerBefore: false),
        Entry(title: "系统工具", icon: "wrench.and.screwdriver", route: .tools, dividerBefore: false),
        Entry(title: "状态面板", icon: "menubar.arrow.up.rectangle", route: .menuPanel, dividerBefore: false),
        Entry(title: "设置", icon: "gearshape", route: .preferencesGeneral, dividerBefore: true),
        Entry(title: "检查更新", icon: "arrow.trianglehead.clockwise.rotate.90", route: nil, dividerBefore: false),
        Entry(title: "关于本应用", icon: "info.circle", route: .about, dividerBefore: false)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(entries) { entry in
                if entry.dividerBefore { Divider().padding(.vertical, 4) }
                menuEntry(entry)
            }
        }
        .padding(10)
        .frame(width: 230)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
    }

    private func menuEntry(_ entry: Entry) -> some View {
        Button {
            guard let route = entry.route else { return }
            navigate(route)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: entry.icon).frame(width: 18)
                Text(entry.title)
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .foregroundStyle(entry.route == nil ? .secondary : .primary)
        }
        .buttonStyle(.plain)
        .disabled(entry.route == nil)
        .accessibilityIdentifier(entry.route.map { "route.\($0.rawValue)" } ?? "menu.disabled.\(entry.title)")
        .accessibilityLabel(entry.route == nil ? "\(entry.title)：未接入" : entry.title)
    }
}
