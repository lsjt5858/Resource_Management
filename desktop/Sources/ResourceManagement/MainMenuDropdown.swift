import ResourceCore
import SwiftUI

/// Dropdown opened from the logo button (reference 02). System quick actions
/// call their real controllers; routed entries navigate to their pages.
struct MainMenuDropdown: View {
    let navigate: (DesktopPage) -> Void
    var onQuickAction: (MainMenuQuickAction) -> Void = { _ in }
    var onDismiss: () -> Void = {}
    @FocusState private var focusedID: String?

    static var enabledIDs: [String] { entries.filter(\.isAvailable).map(\.id) }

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
        let quickAction: MainMenuQuickAction?
        let dividerBefore: Bool

        var isAvailable: Bool { route != nil || quickAction != nil }

        init(_ id: String, _ title: String, _ icon: String,
             route: DesktopPage? = nil, quickAction: MainMenuQuickAction? = nil,
             dividerBefore: Bool = false) {
            self.id = id
            self.title = title
            self.icon = icon
            self.route = route
            self.quickAction = quickAction
            self.dividerBefore = dividerBefore
        }
    }

    // Stable identities survive Dashboard redraws and do not depend on translated labels.
    static let entries: [Entry] = [
        Entry("keepAwake", "保持常亮", "cup.and.saucer", quickAction: .keepAwake),
        Entry("cleanScreen", "清洁屏幕", "sparkles", quickAction: .cleanScreen),
        Entry("externalDisplay", "关闭外屏", "display.2", quickAction: .externalDisplay),
        Entry("fanCooling", "风扇降温", "fan", quickAction: .fanCooling),
        Entry("hideDesktop", "隐藏桌面", "desktopcomputer", quickAction: .hideDesktop),
        Entry("network", "网络与测速", "speedometer", route: .network, dividerBefore: true),
        Entry("ai", "AI 工具清理", "moon", route: .ai),
        Entry("diagnostics", "运行诊断", "stethoscope", route: .diagnostics),
        Entry("settings", "设置", "gearshape", route: .preferencesGeneral, dividerBefore: true),
        Entry("appUpdate", "检查更新", "arrow.clockwise", route: .updates),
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
            guard let entry = Self.entries.first(where: { $0.id == focusedID }) else { return .ignored }
            if let route = entry.route {
                navigate(route)
            } else if let quickAction = entry.quickAction {
                onQuickAction(quickAction)
            } else {
                return .ignored
            }
            return .handled
        }
        .onExitCommand(perform: onDismiss)
    }

    private func menuEntry(_ entry: Entry) -> some View {
        Button {
            guard entry.isAvailable else { return }
            if let route = entry.route {
                navigate(route)
            } else if let quickAction = entry.quickAction {
                onQuickAction(quickAction)
            }
        } label: {
            MenuRowLabel(entry: entry, available: entry.isAvailable, highlighted: focusedID == entry.id)
        }
        .buttonStyle(.plain)
        .focusable(entry.isAvailable)
        .focused($focusedID, equals: entry.id)
        .disabled(!entry.isAvailable)
        .accessibilityIdentifier(entry.route.map { "route.\($0.rawValue)" }
            ?? entry.quickAction.map { "menu.action.\($0.rawValue)" }
            ?? "menu.disabled.\(entry.id)")
        .accessibilityLabel(entry.isAvailable ? entry.title : "\(entry.title)：未接入")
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
