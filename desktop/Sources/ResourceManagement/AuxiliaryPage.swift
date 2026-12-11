import ResourceCore
import SwiftUI

/// Auxiliary surfaces that are not yet owned by the main read-only dashboard:
/// settings, network / speed, the in-app mirror of the menu-bar status panel,
/// and checklist placeholders for tools, diagnostics and about.
///
/// This view only renders data already present in `Snapshot`; every business
/// action on these surfaces is disabled. Navigation back to a surface already
/// hosted by the main dashboard goes through `navigate`.
struct AuxiliaryPage: View {
    let page: DesktopPage
    let snapshot: Snapshot?
    let navigate: (DesktopPage) -> Void

    init(page: DesktopPage, snapshot: Snapshot?, navigate: @escaping (DesktopPage) -> Void) {
        self.page = page
        self.snapshot = snapshot
        self.navigate = navigate
    }

    var body: some View {
        switch page {
        case .preferencesGeneral, .preferencesTools, .preferencesMenu:
            SettingsAuxiliaryView(active: page, navigate: navigate)
        case .network, .speed:
            NetworkAuxiliaryView(active: page, navigate: navigate)
        case .menuPanel:
            MenuPanelAuxiliaryView(snapshot: snapshot)
        case .tools, .diagnostics, .about:
            PlaceholderChecklistView(page: page)
        default:
            HostedFallbackView(page: page, navigate: navigate)
        }
    }
}

/// Read-only formatting shared by the auxiliary surfaces.
enum AuxiliaryFormat {
    static func percent(_ value: Double?) -> String {
        value.map { ($0 / 100).formatted(.percent.precision(.fractionLength(1))) } ?? "未采集"
    }

    static func bytes(_ value: UInt64?) -> String {
        guard let value else { return "未采集" }
        return ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .file)
    }

    static func percentValue(_ value: Double?) -> String {
        guard let value else { return "未采集" }
        return value.formatted(.number.precision(.fractionLength(1)))
    }
}

/// Fallback for routes owned by the main dashboard or still unimplemented
/// there. Offers a jump back to the route's primary surface; never invents
/// local layout for a page without a reference image.
private struct HostedFallbackView: View {
    let page: DesktopPage
    let navigate: (DesktopPage) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(page.title).font(.largeTitle.weight(.semibold))
            Text("该视图由主界面承载；本辅助页不重复实现业务内容。")
                .font(.callout).foregroundStyle(.secondary)
            if page.primary != page {
                Button("返回 \(page.primary.title)") { navigate(page.primary) }
                    .accessibilityIdentifier("route.\(page.primary.rawValue)")
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
