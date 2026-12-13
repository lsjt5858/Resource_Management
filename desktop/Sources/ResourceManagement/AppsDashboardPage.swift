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
    /// 结构崩坏而被跳过的条目数；0 表示本批清单没有坏行。
    let droppedRows: Int
    /// 保留条目中可选元数据字段缺失 / 类型异常的行数；这些行仍展示，字段按未知处理。
    let partialRows: Int
    /// 最近一次读取失败。有旧清单时保留旧清单并标注，无旧清单时进入失败态。
    let loadFailed: Bool
    let busy: Bool
    let onRefresh: () -> Void
    let navigate: (DesktopPage) -> Void

    @Binding var search: String
    @Binding var source: String
    @Binding var reverse: Bool
    @Binding var ordering: AppOrdering
    @FocusState private var searchFocused: Bool

    /// 容量过滤只作用于本页。预览场景可由 harness 注入初始值；正常模式恒为 `.all`。
    @State var sizeFilter: AppSizeFilter

    /// 表格选中身份集合。仅用于行高亮，不触发卸载或任何写操作；身份键 = 清单直出
    /// 的绝对路径，刷新 / 筛选 / 排序后仍能对上同一行。
    @State private var selectedAppIDs: Set<InstalledApp.ID> = []

    private var tabs: [DesktopPage] { DesktopPage.softwareTabs }

    init(
        active: DesktopPage,
        preview: Bool,
        scenario: SoftwarePreviewScenario,
        apps: [InstalledApp]?,
        droppedRows: Int = 0,
        partialRows: Int = 0,
        loadFailed: Bool = false,
        busy: Bool = false,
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
        self.droppedRows = droppedRows
        self.partialRows = partialRows
        self.loadFailed = loadFailed
        self.busy = busy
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

    /// 清单呈现状态：未加载 / 读取中 / 读取失败（无旧清单）/ 已加载（含失败后保留的旧清单）。
    internal enum ListState: Equatable {
        case notLoaded, loading, failed, loaded
    }

    internal var listState: ListState {
        if loadFailed, apps == nil { return .failed }
        guard apps != nil else { return busy ? .loading : .notLoaded }
        return .loaded
    }

    /// 标题计数只在已有可信清单时展示；未加载 / 读取中 / 失败 / 全坏不渲染“0 个”，
    /// 避免把无结果冒充成“空清单”。
    internal var showsInstalledCount: Bool { listState == .loaded && emptyKind != .allRowsDropped }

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
                // 计数只在已有可信清单时展示；未加载 / 读取中 / 失败 / 全坏不显示 0，
                // 避免把无结果冒充成“空清单”。
                if showsInstalledCount, let count = apps?.count {
                    Text("已安装 App \(count) 个")
                        .font(.subheadline)
                }
                if preview { SampleBadge() }
                Spacer()
                TextField("搜索名称或 Bundle ID", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
                    .focused($searchFocused)
                    .focusedSceneValue(\.dashboardFind, preview ? nil : focusSearch)
                    .accessibilityIdentifier("apps.search")
            }
            switch listState {
            case .notLoaded:
                idleBody
            case .loading:
                loadingBody
            case .failed:
                failureBody
            case .loaded:
                loadedBody
            }
        }
    }

    private func focusSearch() {
        searchFocused = true
    }

    private var idleBody: some View {
        ContentUnavailableView(
            preview ? "预览样例 · 尚未生成清单" : "暂无应用清单",
            systemImage: "square.grid.2x2",
            description: Text(preview ? "此为离屏预览状态，不会读取本机目录。" : "点击右上角“刷新”后只读读取 CLI 应用清单。")
        )
    }

    private var loadingBody: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("正在读取应用清单…").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private var failureBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            ContentUnavailableView(
                "应用清单读取失败",
                systemImage: "exclamationmark.triangle",
                description: Text("本次读取没有返回可用清单，也没有可保留的旧结果。未执行任何修改，可重试。")
            )
            Button("重试", action: onRefresh).disabled(preview)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private var loadedBody: some View {
        VStack(alignment: .leading, spacing: 8) {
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
            if loadFailed {
                Label("上次读取未完成，下列为上一次成功读取的清单。", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Text("显示 \(filteredApps.count) 项 · 仅列出 CLI 识别的应用，不含完整 CLI 工具清单")
                .font(.caption)
                .foregroundStyle(.secondary)
            if droppedRows > 0 {
                Text("有 \(droppedRows) 条条目未能解析，已跳过；这不是空清单。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if partialRows > 0 {
                Text("有 \(partialRows) 条条目的部分元数据缺失或类型异常，已按未知处理。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Text("安装日期、最近使用时间未由 CLI 清单采集；本页不读取宿主隐私索引，也不展示或推测时间。")
                .font(.caption)
                .foregroundStyle(.secondary)
            switch emptyKind {
            case .noMatch:
                ContentUnavailableView("没有匹配项", systemImage: "magnifyingglass")
            case .genuinelyEmpty:
                ContentUnavailableView("未发现可识别的应用", systemImage: "square.grid.2x2")
            case .allRowsDropped:
                ContentUnavailableView(
                    "清单条目均未能解析",
                    systemImage: "exclamationmark.triangle",
                    description: Text("CLI 返回的条目结构无法识别；可刷新重试，未执行任何修改。")
                )
            case .rows:
                Table(filteredApps, selection: $selectedAppIDs) {
                    TableColumn("名称") { row in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.name)
                            Text("\(row.size.text ?? "未知") · \(row.source.text ?? "未知")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    TableColumn("Bundle ID") { Text($0.bundle_id.text ?? "未知") }
                    TableColumn("来源") { Text($0.source.text ?? "未知") }.width(90)
                    TableColumn("大小") { Text($0.size.text ?? "未知") }.width(85)
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    internal enum EmptyKind { case rows, noMatch, genuinelyEmpty, allRowsDropped }

    internal var emptyKind: EmptyKind {
        let underlying = apps ?? []
        if filteredApps.isEmpty {
            if underlying.isEmpty {
                return droppedRows > 0 ? .allRowsDropped : .genuinelyEmpty
            }
            return .noMatch
        }
        return .rows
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
