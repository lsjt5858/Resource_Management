import ResourceCore
import SwiftUI

/// Window-local navigation. Tabs within a panel replace its top route; a
/// nested panel (e.g. settings → status panel) keeps its own return location.
struct DashboardNavigation {
    private(set) var primaryRoute: DesktopPage
    private(set) var panels: [DesktopPage] = []
    var panel: DesktopPage? { panels.last }

    init(_ initial: DesktopPage) {
        primaryRoute = Self.isPanel(initial) ? initial.primary : (initial == .mainMenu ? .clean : initial)
        if Self.isPanel(initial) { panels = [initial] }
    }

    static func isPanel(_ page: DesktopPage) -> Bool {
        switch page {
        case .ai, .preferencesGeneral, .preferencesTools, .preferencesMenu,
             .network, .speed, .menuPanel, .diagnostics, .tools, .about: true
        default: false
        }
    }

    mutating func open(_ page: DesktopPage) {
        guard page != .mainMenu, page != (panel ?? primaryRoute) else { return }
        guard Self.isPanel(page) else {
            panels.removeAll()
            primaryRoute = page
            return
        }
        if let index = panels.firstIndex(where: { Self.samePanel($0, page) }) {
            panels.removeSubrange((index + 1)..<panels.count)
            panels[index] = page
        } else {
            panels.append(page)
        }
    }

    mutating func closePanel() { _ = panels.popLast() }

    private static func samePanel(_ lhs: DesktopPage, _ rhs: DesktopPage) -> Bool {
        lhs == rhs || (DesktopPage.settingsTabs.contains(lhs) && DesktopPage.settingsTabs.contains(rhs))
            || (DesktopPage.networkTabs.contains(lhs) && DesktopPage.networkTabs.contains(rhs))
    }
}

enum DashboardKeyboardF077 {
    static func adjacent(to page: DesktopPage, offset: Int) -> DesktopPage? {
        adjacent(to: page.primary, offset: offset, within: DesktopPage.primaryTabs)
    }

    static func adjacent(to page: DesktopPage, offset: Int, within tabs: [DesktopPage]) -> DesktopPage? {
        guard let index = tabs.firstIndex(of: page), tabs.indices.contains(index + offset) else { return nil }
        return tabs[index + offset]
    }

    static let destinations = DesktopPage.primaryTabs.enumerated().map { index, page in
        (digit: String(index + 1), page: page)
    }

    static let settingsDestinations = DesktopPage.settingsTabs
    static let softwareDestinations = DesktopPage.softwareTabs
    static let networkDestinations = DesktopPage.networkTabs

    static func accessibilityLabel(for page: DesktopPage) -> String {
        page.title
    }

    static func accessibilityHint(for page: DesktopPage) -> String {
        if let index = DesktopPage.primaryTabs.firstIndex(of: page) {
            return "切换到\(page.title)，快捷键 ⌘\(index + 1)"
        }
        switch page {
        case .preferencesGeneral, .preferencesTools, .preferencesMenu:
            return "打开设置 · \(page.title.replacingOccurrences(of: "设置 · ", with: ""))"
        case .tools: return "打开系统工具"
        case .ai: return "打开 AI 工具清理与维护"
        case .about: return "打开关于与支持"
        default: return page.title
        }
    }

    static func canRefresh(_ page: DesktopPage, preview: Bool, busy: Bool, hasDisk: Bool, hasProject: Bool) -> Bool {
        guard !preview, !busy else { return false }
        switch page {
        case .status, .apps: return true
        case .disk: return hasDisk
        case .clean: return hasProject
        default: return false
        }
    }
}

typealias DashboardActionF077 = @MainActor () -> Void

private struct DashboardNavigateKey: FocusedValueKey {
    typealias Value = @MainActor (DesktopPage) -> Void
}

private struct DashboardRefreshKey: FocusedValueKey {
    typealias Value = DashboardActionF077
}

private struct DashboardFindKey: FocusedValueKey {
    typealias Value = DashboardActionF077
}

extension FocusedValues {
    var dashboardNavigate: (@MainActor (DesktopPage) -> Void)? {
        get { self[DashboardNavigateKey.self] }
        set { self[DashboardNavigateKey.self] = newValue }
    }

    var dashboardRefresh: DashboardActionF077? {
        get { self[DashboardRefreshKey.self] }
        set { self[DashboardRefreshKey.self] = newValue }
    }

    var dashboardFind: DashboardActionF077? {
        get { self[DashboardFindKey.self] }
        set { self[DashboardFindKey.self] = newValue }
    }
}

struct DashboardCommandsF077: Commands {
    @FocusedValue(\.dashboardNavigate) private var navigate
    @FocusedValue(\.dashboardRefresh) private var refresh
    @FocusedValue(\.dashboardFind) private var find

    var body: some Commands {
        CommandMenu("导航") {
            ForEach(DashboardKeyboardF077.destinations, id: \.page) { destination in
                if let digit = destination.digit.first {
                    Button(destination.page.title) { navigate?(destination.page) }
                        .keyboardShortcut(KeyEquivalent(digit), modifiers: .command)
                        .disabled(navigate == nil)
                }
            }
            Divider()
            Button("设置…") { navigate?(.preferencesGeneral) }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(navigate == nil)
            Button("系统工具") { navigate?(.tools) }
                .keyboardShortcut("t", modifiers: [.command, .option])
                .disabled(navigate == nil)
            Divider()
            Button("刷新当前页") { refresh?() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(refresh == nil)
            Button("查找") { find?() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(find == nil)
        }
    }
}
