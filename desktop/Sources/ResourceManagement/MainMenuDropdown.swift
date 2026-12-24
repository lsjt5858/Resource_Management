import ResourceCore
import SwiftUI

/// Dropdown opened from the logo button (reference 02). System quick actions
/// call their real controllers; routed entries navigate to their pages.
struct MainMenuDropdown: View {
    let navigate: (DesktopPage) -> Void
    var onQuickAction: (MainMenuQuickAction) -> Void = { _ in }
    var onDismiss: () -> Void = {}
    var preview = false
    @State private var statusInputs = MainMenuStatusInputs()
    @State private var fanExpanded = false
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
                if entry.quickAction == .fanCooling, fanExpanded {
                    MenuFanControls(preview: preview)
                        .padding(.leading, 30).padding(.trailing, 4)
                        .padding(.top, 2).padding(.bottom, 5)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .padding(9)
        .frame(width: 208)
        .background {
            RoundedRectangle(cornerRadius: 17).fill(.regularMaterial)
                .overlay { RoundedRectangle(cornerRadius: 17).fill(DashboardTheme.surface) }
        }
        .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(DashboardTheme.line) }
        .shadow(color: .black.opacity(0.36), radius: 18, y: 9)
        .defaultFocus($focusedID, Self.enabledIDs.first)
        .onAppear {
            focusedID = Self.enabledIDs.first
            refreshLiveState()
        }
        .onKeyPress(.upArrow) { focusedID = Self.step(from: focusedID, by: -1); return .handled }
        .onKeyPress(.downArrow) { focusedID = Self.step(from: focusedID, by: 1); return .handled }
        .onKeyPress(.return) {
            guard let entry = Self.entries.first(where: { $0.id == focusedID }) else { return .ignored }
            guard entry.isAvailable else { return .ignored }
            activate(entry)
            return .handled
        }
        .onExitCommand {
            if fanExpanded {
                withAnimation(.easeInOut(duration: 0.16)) { fanExpanded = false }
            } else {
                onDismiss()
            }
        }
    }

    private func activate(_ entry: Entry) {
        if let route = entry.route {
            navigate(route)
        } else if let quickAction = entry.quickAction {
            if quickAction == .fanCooling {
                withAnimation(.easeInOut(duration: 0.16)) { fanExpanded.toggle() }
            } else {
                onQuickAction(quickAction)
            }
        }
    }

    private func refreshLiveState() {
        guard !preview else {
            statusInputs = MainMenuStatusInputs()
            return
        }
        let keepAwake = KeepAwakeController.shared
        let cleanScreen = CleanScreenController.shared
        let displayPower = DisplayPowerController.shared
        let physicalFan = PhysicalFanSession.shared
        let desktopVisibility = DesktopVisibilityController.shared
        displayPower.refresh()
        desktopVisibility.refreshState()
        let external = displayPower.displays.filter { !$0.isBuiltin }
        statusInputs = MainMenuStatusInputs(
            keepAwakeActive: keepAwake.state.isActive,
            cleanScreenActive: cleanScreen.state.isActive,
            externalDisplayCount: external.count,
            externalDisplayOff: external.contains { displayPower.states[$0.id] == false },
            fanTier: physicalFan.verifiedTier ?? physicalFan.activeTier,
            desktopHidden: desktopVisibility.isHidden
        )
    }

    private func statusBadge(for entry: Entry) -> MainMenuStatusBadge? {
        guard !preview, let action = entry.quickAction else { return nil }
        return MainMenuStatusResolver.badge(for: action, inputs: statusInputs)
    }

    private func menuEntry(_ entry: Entry) -> some View {
        Button {
            guard entry.isAvailable else { return }
            activate(entry)
        } label: {
            MenuRowLabel(entry: entry, available: entry.isAvailable,
                         highlighted: focusedID == entry.id, badge: statusBadge(for: entry),
                         fanExpanded: entry.quickAction == .fanCooling ? fanExpanded : nil)
        }
        .buttonStyle(.plain)
        .focusable(entry.isAvailable)
        .focused($focusedID, equals: entry.id)
        .disabled(!entry.isAvailable)
        .accessibilityIdentifier(entry.route.map { "route.\($0.rawValue)" }
            ?? entry.quickAction.map { "menu.action.\($0.rawValue)" }
            ?? "menu.disabled.\(entry.id)")
        .accessibilityLabel(entry.isAvailable ? entry.title : "\(entry.title)：未接入")
        .accessibilityValue(statusBadge(for: entry)?.text ?? (entry.quickAction == .fanCooling && fanExpanded ? "已展开" : ""))
    }

    private struct MenuRowLabel: View {
        let entry: Entry
        let available: Bool
        let highlighted: Bool
        let badge: MainMenuStatusBadge?
        let fanExpanded: Bool?
        @State private var hovered = false

        var body: some View {
            HStack(spacing: 10) {
                Image(systemName: entry.icon)
                    .symbolRenderingMode(.hierarchical)
                    .frame(width: 16)
                Text(entry.title).font(.system(size: 13, weight: .medium))
                Spacer(minLength: 4)
                if let badge {
                    Text(badge.text)
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(badgeTint.opacity(0.16), in: Capsule())
                        .foregroundStyle(badgeTint)
                        .lineLimit(1)
                }
                if let fanExpanded {
                    Image(systemName: fanExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.42))
                        .accessibilityHidden(true)
                } else if badge == nil && entry.route != nil {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.34))
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .foregroundStyle(Color.white.opacity(available ? 0.93 : 0.62))
            .background((hovered || highlighted) && available ? Color.white.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.12), value: hovered)
            .animation(.easeOut(duration: 0.12), value: highlighted)
        }

        private var badgeTint: Color {
            switch badge {
            case .active: return DashboardTheme.mint
            case .muted, .none: return Color.white.opacity(0.5)
            }
        }
    }
}

/// 主菜单内联风扇档位控制：仅展示“降温”“强冷”两个按钮，复用状态页的
/// 随包风扇引擎与持久授权会话；首次切换需要管理员密码，本次运行内切换无需重复。
private struct MenuFanControls: View {
    let preview: Bool
    @ObservedObject private var session = PhysicalFanSession.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if preview {
                Text("预览不读取或调节硬件").font(.caption2).foregroundStyle(.secondary)
            } else {
                if let issue = session.readIssue {
                    Text(issue).font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if session.fans.isEmpty {
                    Text("正在读取风扇…").font(.caption2).foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    fanButton(.cooling)
                    fanButton(.strong)
                }
                statusText
                    .font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task {
            guard !preview else { return }
            await session.refresh(force: true)
        }
    }

    private var statusText: some View {
        if session.busy {
            return Text(session.message ?? "等待系统授权；以硬件回读为准。")
        }
        if let active = session.verifiedTier {
            return Text("\(active.title)运行中并持续保持；再次点击该档位可交回 macOS 自动。")
        }
        if let message = session.message {
            return Text(message)
        }
        if session.systemManaged {
            return Text("当前由 macOS 系统管理；仍可选择降温或强冷手动接管，首次需输入一次管理员密码。")
        }
        return Text("由系统自动调节；首次切换需输入一次管理员密码，本次运行内切换无需重复。")
    }

    private func fanButton(_ tier: FanBurst.Tier) -> some View {
        let selected = session.verifiedTier == tier
        let enabled = !preview && (selected ? session.restoringAvailable : session.canStartBoost(tier))
        return Button {
            if selected {
                session.start(.restore)
            } else {
                session.start(.boost(tier))
            }
        } label: {
            Text(tier.title)
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 24)
                .foregroundStyle(enabled || selected ? Color.primary : Color.secondary)
                .background(selected ? DashboardTheme.amber.opacity(0.24) : Color.primary.opacity(0.08), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("menu.fan.\(tier.rawValue)")
        .help(selected ? "再次点击交回系统自动" : "切换到\(tier.title)档")
    }
}
