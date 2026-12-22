import AppKit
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
    let onOpenUninstallReview: () -> Void

    @Binding var search: String
    @Binding var source: String
    @Binding var reverse: Bool
    @Binding var ordering: AppOrdering
    @FocusState private var searchFocused: Bool
    @FocusState private var searchOpenerFocused: Bool
    @State private var searchOpen = false
    var cancelled = false
    var onStop: () -> Void = {}

    /// 容量过滤只作用于本页。预览场景可由 harness 注入初始值；正常模式恒为 `.all`。
    @State var sizeFilter: AppSizeFilter
    @State private var evidenceFilter: AppListEvidence.Filter = .all
    @State private var runningEvidence: Set<AppListEvidence.Identity> = []
    @State private var updateEvidence: Set<AppListEvidence.Identity> = []
    @Binding private var knownUpdates: AppListEvidence.Updates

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
        onOpenUninstallReview: @escaping () -> Void = {},
        search: Binding<String>,
        source: Binding<String>,
        reverse: Binding<Bool>,
        ordering: Binding<AppOrdering>,
        previewSizeFilter: AppSizeFilter? = nil,
        previewUpdateIgnored: Bool = false,
        knownUpdates: Binding<AppListEvidence.Updates> = .constant(.init()),
        cancelled: Bool = false,
        onStop: @escaping () -> Void = {}
    ) {
        self.cancelled = cancelled
        self.onStop = onStop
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
        self.onOpenUninstallReview = onOpenUninstallReview
        _search = search
        _source = source
        _reverse = reverse
        _ordering = ordering
        _knownUpdates = knownUpdates
        // 仅预览模式采纳注入值；正常运行忽略该参数，回到默认“全部容量”。
        let initialFilter: AppSizeFilter = (preview ? previewSizeFilter : nil) ?? .all
        _sizeFilter = State(initialValue: initialFilter)
    }

    /// 清单呈现状态：未加载 / 读取中 / 读取失败（无旧清单）/ 已加载（含失败后保留的旧清单）。
    internal enum ListState: Equatable {
        case notLoaded, loading, cancelled, failed, loaded
    }

    internal var listState: ListState {
        if loadFailed, apps == nil { return .failed }
        guard apps != nil else { return busy ? .loading : (cancelled ? .cancelled : .notLoaded) }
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
        ).filter { AppListEvidence.matches($0, filter: evidenceFilter, running: runningEvidence, updates: updateEvidence) }
    }

    private var activeFilterCount: Int {
        (source == "全部来源" ? 0 : 1) + (sizeFilter == .all ? 0 : 1) + (evidenceFilter == .all ? 0 : 1)
    }

    var hasActiveFilters: Bool { activeFilterCount > 0 }
    var visibleAppCount: Int { filteredApps.count }

    private func updateFilterEvidence() {
        guard !preview else { return }
        if evidenceFilter == .running { runningEvidence = AppListEvidence.runningApplications() }
        if evidenceFilter == .knownUpdate {
            updateEvidence = knownUpdates.validated { url in
                guard case .success(let current) = AppStoreUpdateBundleReader.read(at: url) else { return nil }
                return current
            }
        }
    }

    private func recordUpdate(_ outcome: AppStoreUpdateOutcome, _ selected: LocalMASApp?) {
        knownUpdates.record(outcome, selected: selected)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            tabStrip
            switch active {
            case .apps: appsBody
            case .updates:
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        AppStoreUpdatePage(preview: preview, scenario: scenario, previewIgnored: previewUpdateIgnored,
                                           onCheckedUpdate: recordUpdate)
                        Divider()
                        CommandLineUpdateView(preview: preview)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            case .startup: StartupInventoryPage(preview: preview, scenario: scenario)
            default: EmptyView()
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 8)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: apps?.map(\.id)) { _, ids in
            guard let ids, !ids.isEmpty || droppedRows == 0 else { return }
            selectedAppIDs.formIntersection(ids)
        }
        .onChange(of: active) { _, page in
            if page == .apps { updateFilterEvidence() }
            else { searchFocused = false }
        }
        .onChange(of: evidenceFilter, initial: true) { _, _ in updateFilterEvidence() }
        .onChange(of: busy) { _, reading in
            if !reading && active == .apps { updateFilterEvidence() }
        }
    }

    private var tabStrip: some View {
        HStack(spacing: 12) {
            HStack(spacing: 0) {
                ForEach(tabs, id: \.self) { tab in
                    Button { navigate(tab) } label: {
                        Text(Self.shortTitle(tab))
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 13)
                            .frame(height: 27)
                            .foregroundStyle(active == tab ? Color.white : Color.white.opacity(0.68))
                            .background(active == tab ? Color.white.opacity(0.14) : .clear, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .modifier(SiblingNavigation(tab: tab, active: active, group: tabs, navigate: navigate))
                    .accessibilityIdentifier("route.\(tab.rawValue)")
                    .accessibilityAddTraits(active == tab ? .isSelected : [])
                }
            }
            .padding(3)
            .background(DashboardTheme.surface, in: Capsule())
            if active == .apps {
                if busy {
                    Button(action: onStop) { Image(systemName: "stop.circle").frame(width: 26, height: 29) }
                        .buttonStyle(.plain).accessibilityLabel("取消读取应用清单")
                } else {
                    Button(action: onRefresh) {
                        Image(systemName: "arrow.clockwise").frame(width: 26, height: 29).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(preview).help("刷新").accessibilityLabel("刷新")
                }
                Spacer(minLength: 8)
                if listState == .loaded { inventoryFilters }
                sortButton(.name)
                sortButton(.size)
                unsupportedSort("最近使用")
                unsupportedSort("安装日期")
                searchControl
                    .focusedSceneValue(\.dashboardFind, preview ? nil : focusSearch)
            } else { Spacer(minLength: 0) }
        }
    }

    private func sortButton(_ order: AppOrdering) -> some View {
        Button {
            if ordering == order { reverse.toggle() }
            else { ordering = order }
        } label: {
            HStack(spacing: 4) {
                Text(order.rawValue)
                if ordering == order { Image(systemName: reverse ? "arrow.down" : "arrow.up").font(.system(size: 9)) }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(ordering == order ? Color.white : Color.white.opacity(0.65))
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(ordering == order ? .isSelected : [])
        .accessibilityValue(ordering == order ? (reverse ? "降序" : "升序") : "未选中")
    }

    private func unsupportedSort(_ title: String) -> some View {
        Text(title).font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white.opacity(0.44))
            .help("\(title)未采集，暂不支持排序")
            .accessibilityLabel("\(title)：未采集，不能排序")
    }

    private var appsBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if showsInstalledCount, let count = apps?.count {
                    Text(hasActiveFilters ? "已安装 App  \(count) 个 · 显示 \(visibleAppCount) 项" : "已安装 App  \(count) 个")
                        .font(.system(size: 13, weight: .semibold))
                }
                if preview { SampleBadge() }
                Spacer()
                Button("卸载只读审查…") { onOpenUninstallReview() }
                    .buttonStyle(.link)
                    .font(.caption)
                    .disabled(busy)
                    .accessibilityIdentifier("apps.uninstallReview")
            }
            switch listState {
            case .notLoaded:
                idleBody
            case .loading:
                loadingBody
            case .cancelled:
                planetState("已取消应用清单读取", note: "没有完成清单读取。", button: "重新读取", action: onRefresh)
            case .failed:
                failureBody
            case .loaded:
                loadedBody
            }
        }
    }

    private var searchControl: some View {
        Group {
            if searchOpen || preview {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索名称或 Bundle ID", text: $search)
                        .textFieldStyle(.plain)
                        .focused($searchFocused)
                        .onAppear { if !preview { searchFocused = true } }
                        .onKeyPress(.escape) {
                            search = ""
                            searchOpen = false
                            searchOpenerFocused = true
                            return .handled
                        }
                        .accessibilityIdentifier("apps.search")
                    if !search.isEmpty {
                        Button(action: clearSearch) { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("清空搜索")
                    }
                }
                .font(.caption).padding(.horizontal, 10)
                .frame(width: 164, height: 29)
                .background(DashboardTheme.surface, in: Capsule())
                .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(DashboardTheme.line).allowsHitTesting(false) }
            } else {
                Button(action: focusSearch) { Image(systemName: "magnifyingglass").frame(width: 29, height: 29) }
                    .buttonStyle(.plain).focusable().focused($searchOpenerFocused)
                    .accessibilityLabel("搜索 App").accessibilityIdentifier("apps.search.open").help("搜索 App（⌘F）")
            }
        }
    }

    private func clearSearch() {
        search = ""
        focusSearch()
    }

    private func focusSearch() {
        searchOpen = true
        if !preview { searchFocused = true }
    }

    private var idleBody: some View {
        planetState(preview ? "预览样例 · 尚未生成清单" : "暂无应用清单",
                    note: preview ? "此为离屏预览状态，不会读取本机目录。" : "只读查看本机已安装的应用。",
                    button: "读取应用清单", action: onRefresh)
    }

    private var loadingBody: some View {
        planetState("正在读取应用清单…", note: "正在获取应用列表，不会修改文件。",
                    button: "取消读取", action: onStop)
    }

    private var failureBody: some View {
        planetState("应用清单读取失败", note: "没有可保留的旧清单。未执行任何修改，可重试。",
                    button: "重试", action: onRefresh)
    }

    private func planetState(_ title: String, note: String, button: String, action: @escaping () -> Void) -> some View {
        GeometryReader { proxy in
            let diameter = min(232, proxy.size.width * 0.28, proxy.size.height * 0.43)
            VStack(spacing: 18) {
                DashboardCenterpiece(page: .apps, diameter: diameter)
                VStack(spacing: 8) {
                    Text(title).font(.system(size: 23, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(note).font(.system(size: 13)).foregroundStyle(.secondary)
                }
                Button(button, action: action)
                    .buttonStyle(DashboardHeroButtonStyle(sampleAppearance: preview)).disabled(preview)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var inventoryFilters: some View {
        Menu {
            Picker("来源", selection: $source) {
                ForEach(appSources, id: \.self) { Text($0).tag($0) }
            }
            Picker("容量", selection: $sizeFilter) {
                ForEach(AppSizeFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("状态", selection: $evidenceFilter) {
                ForEach(AppListEvidence.Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .accessibilityIdentifier("apps.filter.evidence")
        } label: {
            Label(activeFilterCount > 0 ? "筛选（\(activeFilterCount)）" : "筛选", systemImage: "line.3.horizontal.decrease")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(hasActiveFilters ? Color.white : Color.white.opacity(0.65))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityValue(hasActiveFilters ? "已启用 \(activeFilterCount) 项筛选" : "未筛选")
        .accessibilityIdentifier("apps.filters")
    }

    private var loadedBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            if evidenceFilter != .all {
                Text(evidenceFilter == .running ? "仅显示本次取样已确认运行的 App。" : "仅显示本次会话中手动查到更新的 App；不自动联网。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if busy {
                ProgressView("正在刷新，下方仍显示上次清单…").controlSize(.small)
            } else if loadFailed || cancelled {
                Label(loadFailed ? "刷新失败，下方为上次成功的清单。" : "已取消刷新，下方为上次成功的清单。",
                      systemImage: loadFailed ? "exclamationmark.triangle" : "stop.circle")
                    .font(.caption)
                    .foregroundStyle(loadFailed ? Color.orange : Color.secondary)
            }
            if !selectedAppIDs.isEmpty {
                HStack {
                    let visibleSelected = filteredApps.filter { selectedAppIDs.contains($0.id) }.count
                    Text("已勾选 \(selectedAppIDs.count) 项 · 当前可见 \(visibleSelected) 项 · 不会卸载")
                    Button("取消全部勾选") { selectedAppIDs.removeAll() }
                }
                .font(.caption)
            }
            Text("仅列出 CLI 识别的应用，不含完整 CLI 工具清单")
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
            switch emptyKind {
            case .noMatch:
                ContentUnavailableView {
                    Label("没有匹配项", systemImage: "magnifyingglass")
                } description: {
                    Text("可清空搜索或重置筛选。没有匹配证据，不代表 App 未运行或已是最新。")
                } actions: {
                    Button("重置搜索和筛选") {
                        search = ""
                        source = "全部来源"
                        sizeFilter = .all
                        evidenceFilter = .all
                    }
                }
            case .genuinelyEmpty:
                ContentUnavailableView("未发现可识别的应用", systemImage: "square.grid.2x2")
            case .allRowsDropped:
                ContentUnavailableView(
                    "清单条目均未能解析",
                    systemImage: "exclamationmark.triangle",
                    description: Text("CLI 返回的条目结构无法识别；可刷新重试，未执行任何修改。")
                )
            case .rows:
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(filteredApps) { row in appRow(row) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func appRow(_ row: InstalledApp) -> some View {
        let selected = selectedAppIDs.contains(row.id)
        return Button {
            if selected { selectedAppIDs.remove(row.id) }
            else { selectedAppIDs.insert(row.id) }
        } label: {
            HStack(spacing: 14) {
                Group {
                    if preview {
                        Image(systemName: "app")
                            .font(.system(size: 19, weight: .medium))
                            .foregroundStyle(DashboardTheme.amber)
                            .frame(width: 34, height: 34)
                            .background(DashboardTheme.surface, in: RoundedRectangle(cornerRadius: 8))
                    } else {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: row.path))
                            .resizable().scaledToFit().frame(width: 36, height: 36)
                    }
                }
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(row.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text([row.size.text ?? "大小未知", row.source.text].compactMap { $0 }.joined(separator: "  ·  "))
                        .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 12)
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 16)).foregroundStyle(selected ? DashboardTheme.amber : .white.opacity(0.56))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 59)
            .background(DashboardTheme.color(0xc78476).opacity(selected ? 0.11 : 0), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(RoundedRectangle(cornerRadius: 11))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(selected ? "取消勾选；不会卸载" : "勾选应用；不会卸载")
        .help(row.path)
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
