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

    /// 单行展开的卸载抽屉与底部操作栏。点击应用行展开，点击右侧复选框或取消选择收起。
    @State private var selectedAppID: InstalledApp.ID?
    let appMetadata: [String: AppLocalMetadata]
    let backgroundRefreshing: Bool
    @StateObject private var uninstallController: BatchUninstallController
    @State private var scanningAppID: InstalledApp.ID?
    @State private var confirmingUninstall = false
    @State private var executingUninstall = false
    @State private var uninstallNotice: String?
    @State private var removedAppIDs: Set<String> = []
    @State private var timeSort: AppTimeSort?

    private enum AppTimeSort: Equatable { case lastUsed, installedAt }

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
        onStop: @escaping () -> Void = {},
        appMetadata: [String: AppLocalMetadata] = [:],
        backgroundRefreshing: Bool = false
    ) {
        self.appMetadata = appMetadata
        self.backgroundRefreshing = backgroundRefreshing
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
        let controller = BatchUninstallController(
            apps: apps ?? [],
            backend: preview ? PreviewBatchUninstallBackend() : ProcessBatchUninstallBackend()
        )
        if preview {
            controller.configureForPreview()
            let firstID = (apps ?? []).first?.id
            for app in apps ?? [] where app.id != firstID {
                controller.setSelected(false, for: app.id)
            }
            if let firstID { controller.setSelected(true, for: firstID) }
            _selectedAppID = State(initialValue: firstID)
        } else {
            _selectedAppID = State(initialValue: nil)
        }
        _uninstallController = StateObject(wrappedValue: controller)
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
        var list = AppInventoryFilter.apply(
            apps ?? [],
            query: search,
            source: source,
            size: sizeFilter,
            ordering: timeSort == nil ? ordering : .name,
            descending: reverse
        ).filter {
            !removedAppIDs.contains($0.id)
                && AppListEvidence.matches($0, filter: evidenceFilter, running: runningEvidence, updates: updateEvidence)
        }
        if let timeSort {
            list.sort { lhs, rhs in
                let l = metadataSortDate(for: lhs, sort: timeSort)
                let r = metadataSortDate(for: rhs, sort: timeSort)
                switch (l, r) {
                case let (a?, b?) where a != b: return reverse ? a > b : a < b
                case (_?, nil): return true
                case (nil, _?): return false
                default:
                    let cmp = lhs.name.localizedStandardCompare(rhs.name)
                    return cmp == .orderedSame ? lhs.path < rhs.path : (reverse ? cmp == .orderedDescending : cmp == .orderedAscending)
                }
            }
        }
        return list
    }

    private func metadataSortDate(for app: InstalledApp, sort: AppTimeSort) -> Date? {
        let meta = metadata(for: app)
        return sort == .lastUsed ? meta.lastUsedAt : meta.installedAt
    }

    private var selectedApp: InstalledApp? {
        guard let selectedAppID else { return nil }
        return filteredApps.first { $0.id == selectedAppID } ?? (apps ?? []).first { $0.id == selectedAppID }
    }

    private func isRunning(_ app: InstalledApp) -> Bool {
        guard !preview, FileManager.default.fileExists(atPath: app.path),
              let bundleID = app.bundle_id.text, !bundleID.isEmpty else { return false }
        return !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    private func metadata(for app: InstalledApp) -> AppLocalMetadata {
        if preview {
            let index = (apps ?? []).firstIndex(where: { $0.id == app.id }) ?? 0
            let now = Date()
            let lastUsedOffsets: [Double] = [2 * 3_600, 5 * 3_600, 3 * 86_400, 42 * 86_400]
            let installedOffsets: [Double] = [60, 120, 300, 420]
            let i = min(index, 3)
            return AppLocalMetadata(
                version: "1.0.\(3 - i)",
                installedAt: now.addingTimeInterval(-installedOffsets[i] * 86_400),
                lastUsedAt: now.addingTimeInterval(-lastUsedOffsets[i])
            )
        }
        return appMetadata[app.path] ?? .unavailable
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
        .onChange(of: apps?.map(\.id) ?? []) { _, ids in
            if let selectedAppID, !ids.contains(selectedAppID) {
                self.selectedAppID = nil
            }
            guard !preview else { return }
            uninstallController.updateApps(apps ?? [])
        }
        .confirmationDialog(
            selectedApp.map { "卸载「\($0.name)」？" } ?? "卸载所选应用？",
            isPresented: $confirmingUninstall,
            titleVisibility: .visible
        ) {
            Button("移到废纸篓", role: .destructive) { performUninstall() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将把应用包和已勾选的关联数据移到废纸篓；正在运行的应用、系统位置或受保护目标会被阻止。")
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
                if busy || backgroundRefreshing {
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
                timeSortButton(.lastUsed, title: "最近使用")
                timeSortButton(.installedAt, title: "安装日期")
                searchControl
                    .focusedSceneValue(\.dashboardFind, preview ? nil : focusSearch)
            } else { Spacer(minLength: 0) }
        }
    }

    private func sortButton(_ order: AppOrdering) -> some View {
        let active = timeSort == nil && ordering == order
        return Button {
            timeSort = nil
            if ordering == order { reverse.toggle() }
            else { ordering = order }
        } label: {
            HStack(spacing: 4) {
                Text(order.rawValue)
                if active { Image(systemName: reverse ? "arrow.down" : "arrow.up").font(.system(size: 9)) }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(active ? Color.white : Color.white.opacity(0.65))
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityValue(active ? (reverse ? "降序" : "升序") : "未选中")
    }

    private func timeSortButton(_ sort: AppTimeSort, title: String) -> some View {
        let active = timeSort == sort
        return Button {
            if active { reverse.toggle() } else { timeSort = sort; reverse = false }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                if active { Image(systemName: reverse ? "arrow.down" : "arrow.up").font(.system(size: 9)) }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(active ? Color.white : Color.white.opacity(0.65))
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityValue(active ? (reverse ? "降序" : "升序") : "未选中")
    }

    private var appsBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            if preview {
                HStack { Spacer(); SampleBadge() }
            }
            switch listState {
            case .notLoaded:
                if backgroundRefreshing { loadingBody } else { idleBody }
            case .loading:
                loadingBody
            case .cancelled:
                planetState("已取消应用清单读取", note: "没有完成清单读取。", button: "重新读取", action: onRefresh)
            case .failed:
                failureBody
            case .loaded:
                loadedBody
                if let selected = selectedApp {
                    uninstallBar(selected)
                }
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
            if busy || backgroundRefreshing {
                ProgressView("正在刷新，下方仍显示上次清单…").controlSize(.small)
            } else if loadFailed || cancelled {
                Label(loadFailed ? "刷新失败，下方为上次成功的清单。" : "已取消刷新，下方为上次成功的清单。",
                      systemImage: loadFailed ? "exclamationmark.triangle" : "stop.circle")
                    .font(.caption)
                    .foregroundStyle(loadFailed ? Color.orange : Color.secondary)
            }
            if let uninstallNotice {
                Label(compactUninstallNotice(uninstallNotice), systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2)
                    .accessibilityIdentifier("apps.uninstallNotice")
            }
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
                    LazyVStack(spacing: 6) {
                        ForEach(filteredApps) { row in appRow(row) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func appRow(_ row: InstalledApp) -> some View {
        let expanded = selectedAppID == row.id
        let meta = metadata(for: row)
        let active = isRunning(row)
        return VStack(alignment: .leading, spacing: 0) {
            Button { toggleSelection(row) } label: {
                HStack(spacing: 12) {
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
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        HStack(spacing: 6) {
                            Text(meta.version.map { "版本 \($0)" } ?? "版本未采集")
                            Text("·")
                            Text(row.size.text ?? "大小未知")
                            if active {
                                Text("·")
                                Text("活跃中").foregroundStyle(DashboardTheme.mint)
                            } else if let last = AppLocalMetadata.relativeLabel(meta.lastUsedAt) {
                                Text("·")
                                Text("\(last)打开过")
                            }
                        }
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }
                    Spacer(minLength: 12)
                    Image(systemName: expanded ? "checkmark.square.fill" : "square")
                        .font(.system(size: 16)).foregroundStyle(expanded ? DashboardTheme.amber : .white.opacity(0.56))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 62)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(expanded ? .isSelected : [])
            .accessibilityHint(expanded ? "收起卸载清单" : "展开卸载清单")
            .help(row.path)
            if expanded {
                uninstallDrawer(row: row, meta: meta, active: active)
            }
        }
        .background(DashboardTheme.color(0xc78476).opacity(expanded ? 0.11 : 0.045), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            if expanded {
                RoundedRectangle(cornerRadius: 12).strokeBorder(DashboardTheme.line.opacity(0.7)).allowsHitTesting(false)
            }
        }
    }

    private func uninstallDrawer(row: InstalledApp, meta: AppLocalMetadata, active: Bool) -> some View {
        let findings = uninstallController.findingsByApp[row.id] ?? []
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text("待移除").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                if let last = AppLocalMetadata.relativeLabel(meta.lastUsedAt) {
                    Text("· \(last)有活动").font(.caption2).foregroundStyle(.secondary)
                }
                if active {
                    Text("· 活跃中").font(.caption2).foregroundStyle(DashboardTheme.mint)
                }
                Spacer()
                if scanningAppID == row.id { ProgressView().controlSize(.small) }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "checkmark.square.fill").font(.system(size: 14)).foregroundStyle(DashboardTheme.amber)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.name).font(.caption.weight(.semibold))
                    Text(row.path).font(.caption2.monospaced()).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                Spacer(minLength: 8)
                Text(row.size.text ?? "大小未知").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if findings.isEmpty {
                Text(scanningAppID == row.id ? "正在检查关联数据…"
                        : (preview ? "预览样例：不读取本机用户目录。" : "未发现可精确匹配的残留数据；仍可卸载应用包。"))
                    .font(.caption2).foregroundStyle(.secondary).padding(.leading, 22)
            } else {
                ForEach(findings) { finding in
                    let checked = uninstallController.isTargetSelected(finding.path, for: row.id)
                    Button {
                        uninstallController.toggleTarget(finding.path, for: row.id)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: checked ? "checkmark.square.fill" : "square")
                                .font(.system(size: 14))
                                .foregroundStyle(checked ? DashboardTheme.amber : .white.opacity(0.5))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(finding.category).font(.caption.weight(.medium))
                                    if finding.confidence == .nameOnly {
                                        Text("需确认").font(.caption2).foregroundStyle(.orange)
                                    }
                                }
                                Text(finding.displayPath)
                                    .font(.caption2.monospaced()).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength: 8)
                            if let bytes = finding.measuredBytes {
                                Text(DashboardFormat.bytes(bytes)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            } else {
                                Text("—").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(preview || executingUninstall)
                    .accessibilityIdentifier("apps.leftover.\(finding.id)")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 11)
        .padding(.top, 6)
        .overlay(alignment: .top) {
            Divider().opacity(0.3).padding(.horizontal, 14)
        }
    }

    private func uninstallBar(_ row: InstalledApp) -> some View {
        let meta = metadata(for: row)
        return HStack(spacing: 10) {
            if preview {
                Image(systemName: "app").foregroundStyle(DashboardTheme.amber)
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: row.path)).resizable().scaledToFit().frame(width: 24, height: 24)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(row.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text("版本 \(meta.version ?? "未采集") · \(row.size.text ?? "大小未知")")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Button("取消选择") { cancelSelection() }
                .buttonStyle(.link).font(.caption).disabled(executingUninstall)
                .accessibilityIdentifier("apps.uninstall.cancel")
            Spacer(minLength: 8)
            Button(executingUninstall ? "正在卸载…" : "卸载 1 项") {
                confirmingUninstall = true
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(preview || executingUninstall ? Color.secondary : Color.black)
            .padding(.horizontal, 24)
            .frame(height: 32)
            .background(Color.white.opacity(preview || executingUninstall ? 0.35 : 0.94), in: Capsule())
            .disabled(preview || executingUninstall)
            .accessibilityIdentifier("apps.uninstall.execute")
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .background(DashboardTheme.surface, in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(DashboardTheme.line).allowsHitTesting(false) }
        .accessibilityIdentifier("apps.uninstallBar")
    }

    private func toggleSelection(_ row: InstalledApp) {
        if selectedAppID == row.id {
            cancelSelection()
            return
        }
        selectedAppID = row.id
        uninstallNotice = nil
        for appID in uninstallController.selectedAppIDs where appID != row.id {
            uninstallController.setSelected(false, for: appID)
        }
        uninstallController.setSelected(true, for: row.id)
        uninstallController.setMode(.removeAppAndSelectedData, for: row.id)
        uninstallController.setConfirmed(true, for: row.id)
        if uninstallController.findingsByApp[row.id] == nil {
            startRemnantScan(row)
        } else {
            selectAllFindings(for: row.id)
        }
    }

    private func selectAllFindings(for appID: String) {
        guard let findings = uninstallController.findingsByApp[appID] else { return }
        for finding in findings where !uninstallController.isTargetSelected(finding.path, for: appID) {
            uninstallController.toggleTarget(finding.path, for: appID)
        }
    }

    private func startRemnantScan(_ row: InstalledApp, force: Bool = true) {
        guard !preview, force, scanningAppID == nil else { return }
        scanningAppID = row.id
        uninstallNotice = nil
        Task { @MainActor in
            let report = await Task.detached(priority: .utility) {
                AppRemnantAudit.local(app: row)
            }.value
            uninstallController.loadCandidates(report, for: row.id)
            if selectedAppID == row.id {
                // 默认勾选全部候选；名称匹配项仍带“需确认”，用户可逐项取消。
                selectAllFindings(for: row.id)
            }
            if scanningAppID == row.id { scanningAppID = nil }
        }
    }

    private func compactUninstallNotice(_ text: String) -> String {
        let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let limit = 180
        return firstLine.count > limit ? String(firstLine.prefix(limit)) + "…" : firstLine
    }

    private func cancelSelection() {
        if let selectedAppID { uninstallController.setSelected(false, for: selectedAppID) }
        selectedAppID = nil
        uninstallNotice = nil
    }

    private func performUninstall() {
        guard !preview, let row = selectedApp, !executingUninstall else { return }
        executingUninstall = true
        uninstallNotice = nil
        Task { @MainActor in
            let results = await uninstallController.executeQueued()
            executingUninstall = false
            if let result = results[row.id] {
                switch result.outcome {
                case .removedAppAndData:
                    removedAppIDs.insert(row.id)
                    selectedAppID = nil
                    uninstallNotice = "已移到废纸篓：\(row.name)"
                case .removedAppWithDataFailures(let failed):
                    removedAppIDs.insert(row.id)
                    selectedAppID = nil
                    uninstallNotice = "已移到废纸篓：\(row.name)；部分残留未能清理：\(failed.joined(separator: "、"))"
                case .clearedData:
                    uninstallNotice = "已清理所选数据，应用包保留。"
                case .blocked(let reason):
                    uninstallNotice = "已阻止：\(reason)"
                case .failed(let reason):
                    let detail = result.detail.map { "（\($0)）" } ?? ""
                    uninstallNotice = "失败：\(reason)\(detail)"
                }
            } else {
                uninstallNotice = uninstallController.lastMessage ?? "未执行卸载：请确认已选择应用与数据目标。"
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
