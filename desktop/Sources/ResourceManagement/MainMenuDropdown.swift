import ResourceCore
import SwiftUI

/// Dropdown opened from the logo button (reference 02). Entries without a
/// dedicated route are disabled system commands: this pass never registers a
/// real menu-bar agent, brightness/screen/display/fan action, license flow or
/// a third-party updater.
struct MainMenuDropdown: View {
    let navigate: (DesktopPage) -> Void
    var onDismiss: () -> Void = {}
    @FocusState private var focusedID: String?

    static var enabledIDs: [String] { entries.filter { $0.route != nil }.map(\.id) }

    static func step(from current: String?, by offset: Int) -> String? {
        let ids = enabledIDs
        guard !ids.isEmpty else { return nil }
        guard let current, let index = ids.firstIndex(of: current) else {
            return offset < 0 ? ids.last : ids.first
        }
        return ids[(index + offset + ids.count) % ids.count]
    }

    struct Entry: Identifiable {
        let id: String
        let title: String
        let icon: String
        let route: DesktopPage?
        let dividerBefore: Bool

        init(_ id: String, _ title: String, _ icon: String, route: DesktopPage? = nil, dividerBefore: Bool = false) {
            self.id = id
            self.title = title
            self.icon = icon
            self.route = route
            self.dividerBefore = dividerBefore
        }
    }

    // Stable identities survive Dashboard redraws and do not depend on translated labels.
    static let entries: [Entry] = [
        Entry("keepAwake", "保持常亮", "cup.and.saucer"),
        Entry("cleanScreen", "清洁屏幕", "sparkles"),
        Entry("externalDisplay", "关闭外屏", "display.2"),
        Entry("fanCooling", "风扇降温", "fan"),
        Entry("hideDesktop", "隐藏桌面", "desktopcomputer"),
        Entry("network", "网络与测速", "speedometer", route: .network, dividerBefore: true),
        Entry("ai", "AI 工具清理", "moon", route: .ai),
        Entry("diagnostics", "运行诊断", "stethoscope", route: .diagnostics),
        Entry("settings", "设置", "gearshape", route: .preferencesGeneral, dividerBefore: true),
        Entry("appUpdate", "检查更新", "arrow.clockwise"),
        Entry("about", "关于本应用", "info.circle", route: .about)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Self.entries) { entry in
                if entry.dividerBefore {
                    Rectangle().fill(DashboardTheme.line).frame(height: 1).padding(.vertical, 6)
                }
                menuEntry(entry)
            }
        }
        .padding(9)
        .frame(width: 190)
        .background {
            RoundedRectangle(cornerRadius: 17).fill(.regularMaterial)
                .overlay { RoundedRectangle(cornerRadius: 17).fill(DashboardTheme.surface) }
        }
        .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(DashboardTheme.line) }
        .shadow(color: .black.opacity(0.36), radius: 18, y: 9)
        .defaultFocus($focusedID, Self.enabledIDs.first)
        .onAppear { focusedID = Self.enabledIDs.first }
        .onKeyPress(.upArrow) { focusedID = Self.step(from: focusedID, by: -1); return .handled }
        .onKeyPress(.downArrow) { focusedID = Self.step(from: focusedID, by: 1); return .handled }
        .onKeyPress(.return) {
            guard let route = Self.entries.first(where: { $0.id == focusedID })?.route else { return .ignored }
            navigate(route)
            return .handled
        }
        .onExitCommand(perform: onDismiss)
    }

    private func menuEntry(_ entry: Entry) -> some View {
        Button {
            guard let route = entry.route else { return }
            navigate(route)
        } label: {
            MenuRowLabel(entry: entry, available: entry.route != nil, highlighted: focusedID == entry.id)
        }
        .buttonStyle(.plain)
        .focusable(entry.route != nil)
        .focused($focusedID, equals: entry.id)
        .disabled(entry.route == nil)
        .accessibilityIdentifier(entry.route.map { "route.\($0.rawValue)" } ?? "menu.disabled.\(entry.id)")
        .accessibilityLabel(entry.route == nil ? "\(entry.title)：未接入" : entry.title)
    }

    private struct MenuRowLabel: View {
        let entry: Entry
        let available: Bool
        let highlighted: Bool
        @State private var hovered = false

        var body: some View {
            HStack(spacing: 10) {
                Image(systemName: entry.icon).frame(width: 16)
                Text(entry.title).font(.system(size: 13, weight: .medium))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .frame(height: 29)
            .foregroundStyle(Color.white.opacity(available ? 0.93 : 0.62))
            .background((hovered || highlighted) && available ? Color.white.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
        }
    }
}
