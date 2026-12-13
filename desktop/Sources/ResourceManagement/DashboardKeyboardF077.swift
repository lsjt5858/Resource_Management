import ResourceCore
import SwiftUI

enum DashboardKeyboardF077 {
    static let destinations = DesktopPage.primaryTabs.enumerated().map { index, page in
        (digit: String(index + 1), page: page)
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
            Button("刷新当前页") { refresh?() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(refresh == nil)
            Button("查找") { find?() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(find == nil)
        }
    }
}
