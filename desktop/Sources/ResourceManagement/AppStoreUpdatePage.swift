import AppKit
import ResourceCore
import SwiftUI
import UniformTypeIdentifiers

/// Native inventory, receipt-backed Store records and explicitly mapped public release channels.
struct AppStoreUpdatePage: View {
    let preview: Bool
    let scenario: SoftwarePreviewScenario

    /// 仅离屏预览使用：标注当前样例已处于「已忽略」状态；不读写偏好存储。
    private let apps: [InstalledApp]?
    private let metadata: [String: AppLocalMetadata]
    private let inventoryFailed: Bool
    private let inventoryLoading: Bool
    private let navigate: (DesktopPage) -> Void
    private let refreshInventory: () -> Void
    private let previewIgnored: Bool
    private let onCheckedUpdate: (AppStoreUpdateOutcome, LocalMASApp?) -> Void
    /// 可变检测/忽略状态机；可注入以便离屏验收驱动同一生产状态机。
    @StateObject private var model: AppStoreUpdateCheckModel
    @StateObject private var handoff: UpdateHandoffController

    init(
        preview: Bool,
        scenario: SoftwarePreviewScenario,
        previewIgnored: Bool = false,
        preferences: AppStoreUpdateIgnorePreferences? = nil,
        transport: AppStoreLookupTransport? = nil,
        model: AppStoreUpdateCheckModel? = nil,
        seedLocal: LocalMASApp? = nil,
        handoff: UpdateHandoffController? = nil,
        apps: [InstalledApp]? = nil,
        metadata: [String: AppLocalMetadata] = [:],
        inventoryFailed: Bool = false,
        inventoryLoading: Bool = false,
        navigate: @escaping (DesktopPage) -> Void = { _ in },
        refreshInventory: @escaping () -> Void = {},
        onCheckedUpdate: @escaping (AppStoreUpdateOutcome, LocalMASApp?) -> Void = { _, _ in }
    ) {
        self.onCheckedUpdate = onCheckedUpdate
        self.navigate = navigate
        self.refreshInventory = refreshInventory
        self.apps = apps
        self.metadata = metadata
        self.inventoryFailed = inventoryFailed
        self.inventoryLoading = inventoryLoading
        self.preview = preview
        self.scenario = scenario
        self.previewIgnored = previewIgnored
        _model = StateObject(wrappedValue: model ?? AppStoreUpdateCheckModel(
            transport: transport, preferences: preferences, local: seedLocal))
        _handoff = StateObject(wrappedValue: handoff ?? UpdateHandoffController())
    }

    /// 离屏预览样例按场景给出；非预览一律从「未选择」开始。
    internal var sample: AppStoreUpdateOutcome {
        guard preview else { return .notSelected }
        switch scenario {
        case .initial: return .notSelected
        // .result 展示有证据的「满足」档；.empty 展示「未知」档；「不满足」由离线 fixture 覆盖。
        case .result: return .updateAvailable(
            local: Self.sampleLocal,
            remote: Self.sampleRemote(version: "2.4.0", minimumOS: "12.0"),
            requirement: .met)
        case .empty: return .upToDate(
            local: Self.sampleLocal,
            remote: Self.sampleRemote(version: "1.8.2", minimumOS: nil),
            requirement: .unknown)
        case .failure: return .unavailable(.noMatch)
        }
    }

    private var shown: AppStoreUpdateOutcome { preview ? sample : model.outcome }

    /// 离屏验收回读：当前展示结论、已加载规则集、忙碌态与最近一次保存提示。生产界面不另设入口。
    internal var displayedOutcome: AppStoreUpdateOutcome { shown }
    internal var displayedRules: AppStoreUpdateIgnoreSet { model.ignoredSet }
    internal var isBusy: Bool { model.busy }
    internal var currentSaveMessage: String? { model.saveMessage }
    /// 列表回读：非预览为状态机内全部已隐藏规则；预览恒为空，不渲染也不写偏好。
    internal var hiddenRules: [AppStoreUpdateIgnoreRule] { preview ? [] : model.allRules }
    internal var isHiddenListExpanded: Bool { hiddenListExpanded }

    /// 当前命中的忽略规则。预览只按注入的 `previewIgnored` 标注；非预览对照状态机规则集。
    internal var ignoredRule: AppStoreUpdateIgnoreRule? {
        if preview {
            guard previewIgnored, case .updateAvailable = sample else { return nil }
            return Self.sampleIgnoreRule
        }
        return model.matchedRule
    }

    /// 已隐藏列表默认折叠；展开后按 App 标识、渠道、版本逐条列出，可逐条恢复。
    @State private var hiddenListExpanded = false

    @State private var query = ""
    @State private var detailsPath: String?
    @State private var brewExpanded = false
    @ObservedObject private var tools = CommandLineUpdateController.shared
    @State private var showSearch = false
    @FocusState private var searchFocus: Bool
    enum Sort: String, CaseIterable { case name = "名称", size = "大小", recent = "最近使用", installed = "安装日期" }
    enum Filter: String, CaseIterable { case all = "全部来源", store = "App Store", vendor = "独立发行" }
    @State private var sort = Sort.recent
    @State private var reverse = false
    @State private var filter = Filter.all
    @State private var pending: [AppStoreUpdateCheckModel.Check] = []
    @State private var confirmApps = false
    @State private var confirmTools = false
    private var coral: Color { Color(red: 0.86, green: 0.52, blue: 0.45) }

    struct Row: Identifiable {
        let id, name: String
        let version: String?
        let outcome: AppStoreUpdateOutcome
        let rule: AppStoreUpdateIgnoreRule?
        let size: String?, meta: AppLocalMetadata?
        let store: Bool
        let product: UpdateProduct?
        var eligible: Bool {
            if case .updateAvailable(_, _, let requirement) = outcome { return requirement != .notMet }
            return false
        }
        var available: Bool {
            if case .updateAvailable(_, _, let requirement) = outcome { return rule == nil && requirement != .notMet }
            return false
        }
    }

    func rows(matching query: String, sort: Sort? = nil, reverse: Bool = false, filter source: Filter = .all) -> [Row] {
        var inventory = apps ?? []
        let extra = preview ? (scenario == .initial ? [] : [Self.sampleLocal]) : Array(model.picked.values)
        let inventoryPaths = Set(inventory.map(\.id))
        for local in extra.sorted(by: { $0.bundlePath < $1.bundlePath }) where !inventoryPaths.contains(local.bundlePath) {
            inventory.append(InstalledApp(name: URL(fileURLWithPath: local.bundlePath).deletingPathExtension().lastPathComponent,
                                          path: local.bundlePath, bundleID: .value(local.bundleID)))
        }
        let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let list: [Row] = inventory.compactMap { app in
            guard filter.isEmpty || app.name.localizedCaseInsensitiveContains(filter)
                    || app.bundle_id.text?.localizedCaseInsensitiveContains(filter) == true else { return nil }
            let check = preview ? nil : model.checks[app.path]
            let isSample = preview && app.path == Self.sampleLocal.bundlePath
            let value: AppStoreUpdateOutcome = isSample ? sample :
                check?.outcome ?? model.readErrors[app.path].map(AppStoreUpdateOutcome.unavailable) ?? .notSelected
            let version = isSample ? Self.sampleLocal.marketingVersion
                : check?.local.marketingVersion ?? metadata[app.path]?.version ?? model.picked[app.path]?.marketingVersion
            let product = check?.product ?? app.bundle_id.text.flatMap(UpdateProduct.init(bundleID:))
            let store = isSample || check?.local.masReceiptPresent == true || app.source.text == "App Store"
            guard source == .all || (source == .store ? store : product != nil && !store) else { return nil }
            let rule = isSample ? ignoredRule : check?.product == nil ? model.ignoredSet.matchedRule(for: value) : nil
            return Row(id: app.path, name: app.name, version: version, outcome: value, rule: rule,
                       size: app.size.text, meta: metadata[app.path], store: store, product: product)
        }
        guard let sort else { return list }
        func key(_ row: Row) -> Double? {
            switch sort {
            case .name: nil
            case .size: AppOrdering.estimatedBytes(row.size ?? "")
            case .recent: row.meta?.lastUsedAt?.timeIntervalSince1970
            case .installed: row.meta?.installedAt?.timeIntervalSince1970
            }
        }
        return list.sorted { lhs, rhs in
            switch (key(lhs), key(rhs)) {
            case let (a?, b?) where a != b: return reverse ? a > b : a < b
            case (_?, nil): return true
            case (nil, _?): return false
            default:
                let order = lhs.name.localizedStandardCompare(rhs.name)
                return order == .orderedSame ? lhs.id < rhs.id : (sort == .name && reverse ? order == .orderedDescending : order == .orderedAscending)
            }
        }
    }

    private var toolsBusy: Bool { tools.knownToolsBusy || tools.isLoading || tools.isRunningQueue }
    private var allApps: [InstalledApp] { apps ?? [] }

    var body: some View {
        let visible = rows(matching: query, sort: sort, reverse: reverse, filter: filter)
        let available = visible.filter(\.available)
        let installed = visible.filter { !$0.available && $0.rule == nil }
        VStack(alignment: .leading, spacing: 13) {
            toolbar
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    HStack {
                        section("可更新的 App", count: available.count)
                        Spacer()
                        if model.batchBusy { ProgressView().controlSize(.small) }
                        actionText("全部更新") {
                            pending = available.filter(\.eligible).compactMap { model.checks[$0.id] }
                            confirmApps = !pending.isEmpty
                        }.disabled(preview || !available.contains(where: \.eligible) || model.busy || model.batchBusy)
                    }.padding(.vertical, 8)
                    if available.isEmpty {
                        note(model.batchBusy || inventoryLoading ? "正在检查可更新的 App…" :
                             query.isEmpty && filter == .all ? "暂无已确认的可更新 App。" : "没有符合条件的更新。")
                    } else { ForEach(available) { row in appRow(row) } }
                    toolSection
                    section("已安装 App", count: installed.count).padding(.vertical, 9)
                    if installed.isEmpty {
                        note(inventoryFailed ? "应用清单读取不完整，请刷新后重试。" :
                             inventoryLoading ? "正在读取应用清单…" : "没有符合条件的已安装 App。")
                    } else { ForEach(installed) { row in appRow(row) } }
                    if let message = handoff.lastMessage { note(message).accessibilityIdentifier("appStoreUpdate.handoffMessage") }
                    if let message = model.saveMessage { note(message) }
                    if model.cancelled { note("已取消，可重新检查。") }
                    if !preview, model.local == nil, case .unavailable(let reason) = model.outcome { note(reason.title) }
                    if preview, let ignoredRule { note("已忽略示例版本 \(ignoredRule.remoteVersion)。") }
                    hiddenListSection
                    DisclosureGroup("检查范围与其他 App") {
                        VStack(alignment: .leading, spacing: 6) { requestSummary; limitationNote
                            Button("选择其他 App…", action: chooseApp).disabled(preview || model.busy || model.batchBusy)
                        }.padding(.vertical, 6)
                    }.font(.caption).foregroundStyle(.secondary).padding(.vertical, 12)
                }.padding(.horizontal, 16).padding(.trailing, 2)
            }
        }
        .onAppear { if !preview { model.ensurePreferences(); model.revalidateChecks() } }
        .task(id: apps?.map(\.id)) {
            guard !preview else { return }
            await model.scan(allApps, record: onCheckedUpdate)?.value
        }
        .task { if !preview { await tools.checkKnownTools() } }
        .onChange(of: metadata) { _, _ in if !preview { model.revalidateChecks() } }
        .onChange(of: model.outcome) { _, outcome in if !preview { onCheckedUpdate(outcome, model.local) } }
        .onDisappear { model.stop() }
        .confirmationDialog("更新这 \(pending.count) 个 App？", isPresented: $confirmApps) {
            Button("继续更新") { handoff.handoff(pending); pending = [] }
            Button("取消", role: .cancel) { pending = [] }
        } message: {
            Text(pending.map { URL(fileURLWithPath: $0.local.bundlePath).deletingPathExtension().lastPathComponent }.joined(separator: "、")
                 + "\n商店应用共用更新页，其他应用打开官方安装包或应用内更新。安装由你确认。")
        }
        .confirmationDialog("更新全部命令行工具？", isPresented: $confirmTools) {
            Button("更新 \(tools.items.count) 个工具") { tools.selectAll(); Task { await tools.upgradeSelected() } }
            Button("取消", role: .cancel) {}
        } message: { Text(tools.items.map(\.name).joined(separator: "、")) }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            SoftwareTabs(active: .updates, navigate: navigate)
            Button {
                if model.batchBusy || model.busy { model.stop() }
                else {
                    refreshInventory()
                    model.revalidateChecks()
                    model.scan(allApps, force: true, record: onCheckedUpdate)
                    Task { await tools.checkKnownTools() }
                }
            } label: { Image(systemName: model.batchBusy || model.busy ? "stop.circle" : "arrow.clockwise").frame(width: 24, height: 27) }
            .disabled(preview).help("刷新更新清单 / 停止检查").accessibilityLabel("刷新更新清单或停止检查")
            Spacer(minLength: 4)
            Menu {
                Picker("来源", selection: $filter) { ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                Divider()
                Button("选择其他 App…", action: chooseApp).disabled(preview || model.busy || model.batchBusy)
            } label: { Label("筛选", systemImage: "line.3.horizontal.decrease") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().foregroundStyle(.secondary)
            if !showSearch {
                ForEach(Sort.allCases, id: \.self) { key in
                    Button {
                        if sort == key { reverse.toggle() } else { sort = key; reverse = false }
                    } label: {
                        Text(key.rawValue + (sort == key ? (reverse ? " ↓" : " ↑") : ""))
                            .foregroundStyle(sort == key ? .primary : .secondary)
                    }.accessibilityAddTraits(sort == key ? .isSelected : [])
                }
            } else {
                TextField("搜索 App", text: $query).textFieldStyle(.roundedBorder).frame(maxWidth: 180)
                    .focused($searchFocus).onSubmit { searchFocus = false }
                    .onExitCommand { query = ""; showSearch = false }
            }
            Button { toggleSearch() } label: { Image(systemName: showSearch ? "xmark.circle" : "magnifyingglass") }
                .accessibilityLabel(showSearch ? "关闭搜索" : "搜索 App")
                .focusedSceneValue(\.dashboardFind, { showSearch = true; searchFocus = true })
        }.font(.system(size: 12, weight: .semibold)).buttonStyle(.plain)
    }

    private func toggleSearch() {
        showSearch.toggle()
        if showSearch { searchFocus = true } else { query = "" }
    }
    private func section(_ title: String, count: Int) -> some View {
        HStack(spacing: 8) { Text(title); Text("\(count) 个").foregroundStyle(.secondary) }
            .font(.system(size: 12, weight: .semibold))
    }
    private func actionText(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.plain).foregroundStyle(coral).font(.system(size: 12, weight: .semibold))
    }
    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).padding(.vertical, 5)
    }
    private var toolSection: some View {
        let names = preview ? ["Codex", "android-platform-tools"] : tools.items.map(\.name)
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button { brewExpanded.toggle() } label: {
                    HStack(spacing: 6) {
                        Text(names.isEmpty ? "命令行工具" : "\(names.count) 个命令行工具，包括 " + names.prefix(2).joined(separator: "、"))
                        Image(systemName: brewExpanded ? "chevron.down" : "chevron.right").font(.caption2)
                    }
                }.buttonStyle(.plain).font(.system(size: 12, weight: .semibold))
                if !preview && toolsBusy { ProgressView().controlSize(.small) }
                Spacer()
                actionText("全部更新") { confirmTools = true }.disabled(preview || names.isEmpty || toolsBusy)
            }.padding(.vertical, 13)
            if brewExpanded { CommandLineUpdateView(preview: preview) }
            if !preview, let message = tools.toolsNotice { note(message) }
            if !preview, let message = tools.lastMessage, !brewExpanded { note(message) }
        }
    }

    private func appRow(_ row: Row) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 14) {
                if preview {
                    Image(systemName: row.available ? "square.and.pencil" : "app.fill")
                        .font(.system(size: 23)).frame(width: 34, height: 34).foregroundStyle(.tint)
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: row.id)).resizable().frame(width: 34, height: 34)
                }
                Button { detailsPath = detailsPath == row.id ? nil : row.id } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) { Text(row.name).lineLimit(1)
                            if row.available && row.store { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary) }
                        }.font(.system(size: 14, weight: .semibold))
                        HStack(spacing: 7) {
                            Text(row.version ?? "版本未知")
                            if row.available, case .updateAvailable(_, let remote, _) = row.outcome {
                                Text("→  " + remote.version).foregroundStyle(coral)
                                if row.store { Text("·  App Store") }
                                else if row.product == .pycharm { Text("·  需在 App 内更新") }
                            } else {
                                if let size = row.size, AppOrdering.estimatedBytes(size) != nil { Text("·  " + size) }
                                if let date = AppLocalMetadata.relativeLabel(row.meta?.lastUsedAt) { Text("·  " + date + "有活动") }
                                if row.store { Text("·  App Store") }
                            }
                        }.font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).help(row.id)
                if row.available {
                    Button(row.product == .pycharm ? "打开" : "更新") {
                        if let check = model.checks[row.id] { handoff.handoff([check]) }
                    }.buttonStyle(.plain).foregroundStyle(coral).font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 16).padding(.vertical, 6).background(coral.opacity(0.12), in: Capsule())
                        .disabled(preview || !row.eligible || model.batchBusy || model.busy)
                        .help(!row.eligible ? "本机系统低于最低要求" : row.store ? "前往 App Store 更新页" : row.product == .pycharm ? "打开应用内更新" : "打开官方安装包下载地址")
                }
            }.frame(minHeight: 62)
            if detailsPath == row.id {
                VStack(alignment: .leading, spacing: 5) {
                    switch row.outcome {
                    case .updateAvailable(let app, let remote, let requirement), .upToDate(let app, let remote, let requirement):
                        if row.product == nil { localSummary(app, remote: remote, requirement: requirement) }
                        else { note("发行目录：Homebrew Cask · " + requirementText(requirement, minimum: remote.minimumOSVersion)) }
                        if case .upToDate = row.outcome { note("本次检查未发现更高版本。") }
                    case .unavailable(let reason): note(reason.title)
                    default: note("尚无可核实的更新记录。")
                    }
                    HStack {
                        Button("重新检查") { model.check(at: row.id) }
                        if row.available, row.product == nil {
                            Button("忽略此版本") { if let check = model.checks[row.id] { model.ignore(check) } }
                        }
                    }.disabled(preview || model.busy || model.batchBusy)
                }.padding(.leading, 48).padding(.bottom, 6)
            }
        }
    }

    private var requestSummary: some View {
        let request = AppStoreLookupRequest(bundleID: displayedBundleID, country: "cn")
        return VStack(alignment: .leading, spacing: 4) {
            labelRow("目的地", request.destination)
            labelRow("发送字段", request.sentFields.map { "\($0.name)=\($0.value)" }.joined(separator: " · "))
        }
    }

    private var displayedBundleID: String {
        switch shown {
        case .selectedLocally(let app), .upToDate(let app, _, _), .updateAvailable(let app, _, _):
            return app.bundleID
        case .notSelected, .unavailable:
            return model.local?.bundleID ?? "<所选 Bundle ID>"
        }
    }

    private func labelRow(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(name).font(.caption).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
            Text(value).font(.callout).monospacedDigit()
        }
    }

    private func localSummary(
        _ app: LocalMASApp,
        remote: AppStoreRemoteEntry?,
        requirement: AppStoreOSRequirement
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            labelRow("Bundle ID", app.bundleID)
            labelRow("本机版本", app.marketingVersion)
            if let remote {
                labelRow("远端版本", remote.version)
                if let name = remote.name { labelRow("名称", name) }
                if let seller = remote.seller { labelRow("开发者", seller) }
                labelRow("最低系统", requirementText(requirement, minimum: remote.minimumOSVersion))
            }
            labelRow("MAS 收据", app.masReceiptPresent ? "存在（仅作范围提示）" : "未发现")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
    }

    private func requirementText(_ requirement: AppStoreOSRequirement, minimum: String?) -> String {
        switch requirement {
        case .met:
            let required = minimum.map { "要求 macOS \($0) · " } ?? ""
            return "\(required)满足（满足不等于可安装）"
        case .notMet:
            let required = minimum.map { "要求 macOS \($0) · " } ?? ""
            return "\(required)不满足（本机低于商店要求）"
        case .unknown:
            return "未知（缺少可核实的版本字段）"
        }
    }

    @ViewBuilder private var hiddenListSection: some View {
        if !preview, !model.allRules.isEmpty {
            DisclosureGroup(isExpanded: $hiddenListExpanded) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(model.allRules, id: \.self) { rule in
                        hiddenRuleRow(rule)
                    }
                }
                .padding(.top, 8)
            } label: {
                HStack(spacing: 8) {
                    Text("已忽略的版本").font(.subheadline)
                    Text("\(model.allRules.count) 条").font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func hiddenRuleRow(_ rule: AppStoreUpdateIgnoreRule) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(rule.bundleID).font(.callout).monospacedDigit()
                HStack(spacing: 8) {
                    Text(channelLabel(rule.channel))
                    Text("版本 \(rule.remoteVersion)")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Button("恢复提醒") { model.restoreRule(rule) }.disabled(model.busy)
        }
    }

    private func channelLabel(_ channel: AppStoreIgnoreChannel) -> String {
        switch channel {
        case .macAppStoreCN: "中国区 Mac App Store"
        }
    }

    private var limitationNote: some View {
        Text("自动检查仅查询有商店收据的 App 和已收录的发行渠道。商店请求只发送单个 Bundle ID、地区和条目类型；不发送完整清单。其他 App 可手动检查。独立发行版从公开目录核对版本，安装由 App Store、厂商安装包或应用自身完成。")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func chooseApp() {
        guard !preview else { return }
        model.choose {
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.allowedContentTypes = [.applicationBundle]
            panel.prompt = "选择"
            guard panel.runModal() == .OK, let url = panel.url else { return nil }
            query = ""
            return AppStoreUpdateBundleReader.read(at: url)
        }
    }
}

// MARK: - 离屏预览确定性样例（仅 preview == true 使用）

extension AppStoreUpdatePage {
    internal static var sampleLocal: LocalMASApp {
        LocalMASApp(
            bundlePath: "/Applications/PreviewEditor.app",
            bundleID: "dev.example.preview.editor",
            marketingVersion: "1.8.2",
            masReceiptPresent: true
        )
    }

    /// 离屏预览用的样例忽略规则，与 `.result` 样例远端版本精确对应；不写入任何偏好。
    internal static var sampleIgnoreRule: AppStoreUpdateIgnoreRule? {
        AppStoreUpdateIgnoreRule(
            bundleID: sampleLocal.bundleID,
            channel: .macAppStoreCN,
            remoteVersion: "2.4.0"
        )
    }

    internal static func sampleRemote(version: String, minimumOS: String?) -> AppStoreRemoteEntry {
        AppStoreRemoteEntry(
            bundleID: sampleLocal.bundleID,
            version: version,
            name: "预览样例编辑器",
            seller: "示例开发者",
            minimumOSVersion: minimumOS
        )
    }
}

struct SoftwareTabs: View {
    let active: DesktopPage
    let navigate: (DesktopPage) -> Void
    var body: some View {
        HStack(spacing: 0) {
            ForEach(DesktopPage.softwareTabs, id: \.self) { tab in
                Button { navigate(tab) } label: {
                    Text(AppsDashboardPage.shortTitle(tab))
                        .font(.system(size: 13, weight: .semibold)).padding(.horizontal, 13).frame(height: 27)
                        .foregroundStyle(active == tab ? Color.white : Color.white.opacity(0.68))
                        .background(active == tab ? Color.white.opacity(0.14) : .clear, in: Capsule()).contentShape(Capsule())
                }.buttonStyle(.plain)
                    .modifier(SiblingNavigation(tab: tab, active: active, group: DesktopPage.softwareTabs, navigate: navigate))
                    .accessibilityIdentifier("route.\(tab.rawValue)").accessibilityAddTraits(active == tab ? .isSelected : [])
            }
        }.padding(3).background(DashboardTheme.surface, in: Capsule())
    }
}
