import ResourceCore
import SwiftUI

/// Sample state is passed only to the offscreen preview. Normal pages start
/// unchecked and perform read-only work only on explicit user action.
enum SoftwarePreviewScenario: String, CaseIterable {
    case initial, result, empty, failure
}

/// Software navigation: the installed apps list, single-app update check, and
/// launchd configuration inventory each own a separate data source.
struct AppsDashboardPage: View {
    let active: DesktopPage
    let preview: Bool
    let scenario: SoftwarePreviewScenario
    let previewUpdateIgnored: Bool
    let apps: [InstalledApp]?
    let onRefresh: () -> Void
    let navigate: (DesktopPage) -> Void

    @Binding var search: String
    @Binding var source: String
    @Binding var reverse: Bool
    @Binding var ordering: AppOrdering

    /// 容量过滤只作用于本页。预览场景可由 harness 注入初始值；正常模式恒为 `.all`。
    @State var sizeFilter: AppSizeFilter

    private var tabs: [DesktopPage] { DesktopPage.softwareTabs }

    init(
        active: DesktopPage,
        preview: Bool,
        scenario: SoftwarePreviewScenario,
        apps: [InstalledApp]?,
        onRefresh: @escaping () -> Void,
        navigate: @escaping (DesktopPage) -> Void,
        search: Binding<String>,
        source: Binding<String>,
        reverse: Binding<Bool>,
        ordering: Binding<AppOrdering>,
        previewSizeFilter: AppSizeFilter? = nil,
        previewUpdateIgnored: Bool = false
    ) {
        self.active = active
        self.preview = preview
        self.scenario = scenario
        self.previewUpdateIgnored = preview && previewUpdateIgnored
        self.apps = apps
        self.onRefresh = onRefresh
        self.navigate = navigate
        _search = search
        _source = source
        _reverse = reverse
        _ordering = ordering
        // 仅预览模式采纳注入值；正常运行忽略该参数，回到默认“全部容量”。
        let initialFilter: AppSizeFilter = (preview ? previewSizeFilter : nil) ?? .all
        _sizeFilter = State(initialValue: initialFilter)
    }

    private var appSources: [String] {
        AppInventoryFilter.sourceOptions(in: apps ?? [])
    }

    private var filteredApps: [InstalledApp] {
        AppInventoryFilter.apply(
            apps ?? [],
            query: search,
            source: source,
            size: sizeFilter,
            ordering: ordering,
            descending: reverse
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            tabStrip
            switch active {
            case .apps: appsBody
            case .updates: AppStoreUpdatePage(preview: preview, scenario: scenario, previewIgnored: previewUpdateIgnored)
            case .startup: StartupInventoryPage(preview: preview, scenario: scenario)
            default: EmptyView()
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var tabStrip: some View {
        HStack(spacing: 8) {
            ForEach(tabs, id: \.self) { tab in
                Button {
                    navigate(tab)
                } label: {
                    Text(Self.shortTitle(tab))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("route.\(tab.rawValue)")
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(active == tab ? Color.primary.opacity(0.12) : Color.clear)
                )
                .foregroundStyle(active == tab ? Color.primary : Color.secondary)
            }
            Spacer()
            if active == .apps {
                Button("刷新", action: onRefresh).disabled(preview)
            }
        }
    }

    private var appsBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("已安装 App \(filteredApps.count) 个")
                    .font(.subheadline)
                if preview { SampleBadge() }
                Spacer()
                TextField("搜索名称或 Bundle ID", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
            }
            HStack {
                Picker("来源", selection: $source) {
                    ForEach(appSources, id: \.self) { Text($0).tag($0) }
                }.fixedSize()
                Picker("容量", selection: $sizeFilter) {
                    ForEach(AppSizeFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.fixedSize()
                Picker("排序", selection: $ordering) {
                    ForEach(AppOrdering.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.fixedSize()
                Button(reverse ? "降序" : "升序") { reverse.toggle() }
                    .help("大小未知的条目始终排在末尾")
                Spacer()
            }
            if apps != nil {
                Text("显示 \(filteredApps.count) 项 · 仅列出 CLI 识别的应用，不含完整 CLI 工具清单")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("安装日期、最近使用时间未由 CLI 清单采集；本页不读取宿主隐私索引，也不展示或推测时间。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if filteredApps.isEmpty {
                    ContentUnavailableView("没有匹配项", systemImage: "magnifyingglass")
                } else {
                    Table(filteredApps) {
                        TableColumn("名称") { row in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.name)
                                Text("\(row.size) · \(row.source)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        TableColumn("Bundle ID", value: \.bundle_id)
                        TableColumn("来源", value: \.source).width(90)
                        TableColumn("大小", value: \.size).width(85)
                    }
                    .frame(maxHeight: .infinity)
                }
            } else if !preview {
                ContentUnavailableView("暂无应用清单", systemImage: "square.grid.2x2")
            }
        }
    }

    static func shortTitle(_ page: DesktopPage) -> String {
        switch page {
        case .apps: "卸载"
        case .updates: "更新"
        case .startup: "启动项"
        default: page.title
        }
    }
}
