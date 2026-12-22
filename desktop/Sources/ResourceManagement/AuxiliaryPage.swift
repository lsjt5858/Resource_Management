import ResourceCore
import SwiftUI

/// Settings, summaries from the existing snapshot, and local tools and support.
struct AuxiliaryPage: View {
    let page: DesktopPage
    let snapshot: Snapshot?
    let navigate: (DesktopPage) -> Void
    let preview: Bool
    let statusNotifications: StatusNotificationCoordinatorF070?

    let openExclusions: (() -> Void)?
    let interruption: Dashboard.ReadInterruption?
    let onOpenStatus: (() -> Void)?
    let networkSamples: [NetworkTrendSeries.Sample]

    init(page: DesktopPage, snapshot: Snapshot?, navigate: @escaping (DesktopPage) -> Void, preview: Bool = false,
         statusNotifications: StatusNotificationCoordinatorF070? = nil, openExclusions: (() -> Void)? = nil,
         interruption: Dashboard.ReadInterruption? = nil, onOpenStatus: (() -> Void)? = nil,
         networkSamples: [NetworkTrendSeries.Sample] = []) {
        self.networkSamples = networkSamples
        self.openExclusions = openExclusions
        self.interruption = interruption
        self.onOpenStatus = onOpenStatus
        self.statusNotifications = statusNotifications
        self.page = page
        self.snapshot = snapshot
        self.navigate = navigate
        self.preview = preview
    }

    var body: some View {
        switch page {
        case .preferencesGeneral, .preferencesTools, .preferencesMenu:
            SettingsAuxiliaryView(active: page, navigate: navigate, preview: preview,
                                  statusNotifications: statusNotifications, openExclusions: openExclusions)
        case .network, .speed:
            NetworkAuxiliaryView(active: page, snapshot: snapshot, navigate: navigate,
                                 interruption: interruption, onOpenStatus: onOpenStatus, networkSamples: networkSamples, preview: preview)
        case .menuPanel:
            MenuPanelAuxiliaryView(snapshot: snapshot, preview: preview)
        case .diagnostics:
            DiagnosticsPage(snapshot: snapshot, preview: preview, navigate: navigate)
        case .tools:
            SystemToolsView(preview: preview)
        case .about:
            AboutSupportF076View(preview: preview)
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
