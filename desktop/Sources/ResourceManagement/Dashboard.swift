import AppKit
import ResourceCore
import SwiftUI
import UniformTypeIdentifiers

@main struct ResourceManagementApp: App {
    @NSApplicationDelegateAdaptor(ResourceManagementAppDelegate.self) private var appDelegate
    @StateObject private var exclusionPreferences = CandidateExclusionPreferences()

    var body: some Scene {
        WindowGroup("资源管理") {
            Dashboard(exclusionPreferences: exclusionPreferences).frame(minWidth: 820, minHeight: 530)
        }
    }
}

private final class ResourceManagementAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let app = notification.object as? NSApplication else { return }

        // 通过 swift run 启动的可执行文件需要显式注册为普通应用，才会出现在 Dock。
        _ = app.setActivationPolicy(.regular)

        // SwiftPM's Bundle.module traps if the executable's resource bundle is missing.
        let bundleURL = Bundle.main.bundleURL.appendingPathComponent("ResourceManagement_ResourceManagement.bundle")
        guard Bundle(url: bundleURL) != nil,
              let url = Bundle.module.url(forResource: "ProjectLogo", withExtension: "png"),
              let image = NSImage(contentsOf: url), image.isValid else { return }

        app.applicationIconImage = image
    }
}

private enum Page: String, CaseIterable, Identifiable {
    case status = "系统状态", disk = "磁盘分析", apps = "已装软件", clean = "清理与回收", updates = "软件更新与启动项", ai = "AI 数据", tools = "系统维护与工具"
    var id: Self { self }
    var icon: String {
        switch self {
        case .status: "waveform.path.ecg"
        case .disk: "internaldrive"
        case .apps: "square.grid.2x2"
        case .clean: "trash"
        case .updates: "arrow.trianglehead.clockwise.rotate.90"
        case .ai: "shippingbox"
        case .tools: "wrench.and.screwdriver"
        }
    }
    var pending: String {
        switch self {
        case .updates: "待补第三方更新检测、启动项列表和权限保护。当前仅可查看已安装软件。"
        case .ai: "待补缓存、会话及工作树的归属判定；当前不会扫描或修改这些数据。"
        case .tools: "待补菜单栏、系统维护及硬件工具。当前不申请管理员权限。"
        default: ""
        }
    }
}

private struct Dashboard: View {
    @ObservedObject var exclusionPreferences: CandidateExclusionPreferences
    @State private var selection: Page? = .status
    @State private var snapshot: Snapshot?
    @State private var report: DiskReport?
    @State private var apps: [InstalledApp]?
    @State private var directory: URL?
    @State private var showingPicker = false
    @State private var search = ""
    @State private var source = "全部来源"
    @State private var reverse = false
    @State private var ordering: AppOrdering = .name
    @State private var showLargeFiles = false
    @State private var candidateRoot: URL?
    @State private var candidates: CandidateReviewSession?
    @State private var candidateSnapshot = UUID()
    @State private var candidateScanRevision: UUID?
    @State private var showingExclusions = false
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var busy = false
    @State private var issue: String?

    private var visible: Page { selection ?? .status }
    private var pageSelection: Binding<Page?> {
        Binding(get: { selection }, set: { page in
            if selection == .clean && page != .clean { candidates?.resetSelection() }
            selection = page
        })
    }
    private var appSources: [String] { ["全部来源"] + Set((apps ?? []).map(\.source)).sorted() }
    private var filteredApps: [InstalledApp] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return ordering.arrange((apps ?? []).filter { row in
            (source == "全部来源" || row.source == source) &&
            (query.isEmpty || [row.name, row.bundle_id, row.uninstall_name].contains { $0.localizedCaseInsensitiveContains(query) })
        }, descending: reverse)
    }

    var body: some View {
        NavigationSplitView {
            List(selection: pageSelection) {
                Section("已接入 · 只读") {
                    ForEach([Page.status, .disk, .apps, .clean]) { item in Label(item.rawValue, systemImage: item.icon).tag(item) }
                }
                Section("待开发") {
                    ForEach([Page.updates, .ai, .tools]) { item in Label(item.rawValue, systemImage: item.icon).tag(item) }
                }
            }.navigationSplitViewColumnWidth(min: 170, ideal: 190)
        } detail: {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(visible.rawValue).font(.largeTitle.weight(.semibold))
                        Text("当前版本只读取数据，不执行清理、卸载或系统设置更改。").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if visible == .disk || visible == .clean { Button(visible == .clean ? "选择项目…" : "选择目录…") { showingPicker = true } }
                    if busy { Button("取消读取") { stop() } }
                    else if visible == .status || visible == .apps || (visible == .disk && directory != nil) || (visible == .clean && candidateRoot != nil) {
                        Button("刷新") { refresh() }
                    }
                }
                if busy { ProgressView("正在后台读取…").controlSize(.small) }
                if let issue { Label(issue, systemImage: "exclamationmark.circle").foregroundStyle(.orange).accessibilityLabel(issue) }
                Group {
                    switch visible {
                    case .status: statusPage
                    case .disk: diskPage
                    case .apps: appsPage
                    case .clean: cleanPage
                    default: ContentUnavailableView("待开发", systemImage: visible.icon, description: Text(visible.pending))
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }.padding(24)
        }
        .task { if snapshot == nil && !busy && visible == .status { refresh() } }
        .onChange(of: selection) { _, new in
            stop(); issue = nil
            if new == .apps && apps == nil { refresh() }
            if new == .status && snapshot == nil { refresh() }
        }
        .onReceive(exclusionPreferences.$rules, perform: exclusionsChanged)
        .onDisappear { candidates?.resetSelection(); stop() }
        .fileImporter(isPresented: $showingPicker, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                if visible == .clean { candidateRoot = url; refresh() }
                else if visible == .disk { showLargeFiles = false; pick(url) }
            case .failure(let error): if (error as NSError).code != NSUserCancelledError { issue = error.localizedDescription }
            }
        }
    }

    private var statusPage: some View {
        ScrollView {
            if let snapshot {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 10) {
                        metric("健康分", snapshot.health_score.map { $0.formatted(.number.precision(.fractionLength(0))) } ?? "未采集")
                        metric("CPU", percent(snapshot.cpu?.usage), snapshot.cpu?.logical_cpu.map { "\($0) 个逻辑核心" })
                        metric("内存", percent(snapshot.memory?.used_percent), snapshot.memory?.used.map { "已用 \(bytes($0))" })
                    }
                    if let sampled = snapshot.collected_at { Text("快照：\(sampled)").font(.caption).foregroundStyle(.secondary) }
                    if let cores = snapshot.cpu?.per_core, !cores.isEmpty {
                        GroupBox("各逻辑核心") { Text(cores.enumerated().map { "\($0.offset + 1)：\(percent($0.element))" }.joined(separator: "  ")).font(.caption).frame(maxWidth: .infinity, alignment: .leading).padding(4) }
                    }
                    GroupBox("磁盘卷") {
                        VStack(alignment: .leading, spacing: 8) {
                            if let disks = snapshot.disks, !disks.isEmpty {
                                ForEach(Array(disks.enumerated()), id: \.offset) { _, row in
                                    HStack { Text(row.mount).lineLimit(1); Spacer(); Text("\(bytes(row.used)) / \(bytes(row.total))").monospacedDigit() }
                                }
                            } else { Text("没有可显示的卷数据").foregroundStyle(.secondary) }
                        }.padding(4)
                    }
                }
            } else if !busy { ContentUnavailableView("暂无快照", systemImage: "waveform.path", description: Text("点击刷新读取当前状态。")) }
        }
    }

    @ViewBuilder private var diskPage: some View {
        if let report {
            VStack(alignment: .leading, spacing: 8) {
                Text(report.path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                HStack {
                    if directory?.deletingLastPathComponent().path != directory?.path, let parent = directory?.deletingLastPathComponent() {
                        Button("上一级") { pick(parent) }
                    }
                    Text(scanDescription(report.scan_status, report.total_size))
                    if let files = report.total_files { Text("已统计 \(files) 个文件").foregroundStyle(.secondary) }
                    else if report.scan_status == "complete" { Text("未计入文件").foregroundStyle(.secondary) }
                }.font(.callout)
                Picker("视图", selection: $showLargeFiles) {
                    Text("目录内容").tag(false)
                    Text("最大文件").tag(true)
                }.pickerStyle(.segmented)
                if showLargeFiles {
                    let files = report.rankedLargeFiles
                    Text("按上游返回的扫描范围和占用排序；未返回时不代表不存在大文件。").font(.caption).foregroundStyle(.secondary)
                    if files.isEmpty {
                        ContentUnavailableView("没有返回大文件", systemImage: "doc", description: Text(report.scan_status == "complete" ? "扫描未找到符合上游条件的文件。" : "本次结果未完整覆盖该目录。"))
                    } else {
                        Table(files) {
                            TableColumn("文件") { row in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.name)
                                    Text(row.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                }
                            }
                            TableColumn("占用") { Text(scanDescription("complete", $0.size)).monospacedDigit() }.width(100)
                            TableColumn("打开位置") { row in revealButton(row.path, report: report) }.width(120)
                        }
                    }
                } else if let entries = report.entries, !entries.isEmpty {
                    Table(entries.sorted { $0.size == $1.size ? $0.path < $1.path : $0.size > $1.size }) {
                        TableColumn("名称") { entry in
                            if entry.is_dir { Button { pick(URL(fileURLWithPath: entry.path)) } label: { Label(entry.name, systemImage: "folder") }.buttonStyle(.plain).help("进入目录") }
                            else { Label(entry.name, systemImage: "doc") }
                        }
                        TableColumn("占用") { Text(scanDescription($0.scan_status, $0.size)).monospacedDigit() }.width(min: 120, ideal: 150)
                        TableColumn("打开位置") { row in revealButton(row.path, report: report) }.width(120)
                    }
                } else { ContentUnavailableView(report.scan_status == "complete" ? "目录为空" : "没有可读取的条目", systemImage: "folder") }
            }
        } else if !busy { ContentUnavailableView("先选择目录", systemImage: "folder", description: Text("结果按占用排序。部分或无法读取的结果不计作空目录。")) }
    }

    private func revealButton(_ path: String, report: DiskReport) -> some View {
        Button("在访达显示") {
            guard let url = report.revealURL(for: path) else {
                issue = "项目已移动、不可访问，或不在当前扫描目录内。请刷新后重试。"
                return
            }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }.buttonStyle(.link)
    }

    private var cleanPage: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("只预览你选中的项目根目录。按项目标记识别候选项，并检查可见进程的打开项和 Git 索引；这些结果不能用来判断能否安全删除。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                if let candidateRoot { Text(candidateRoot.path).lineLimit(1).truncationMode(.middle).textSelection(.enabled) }
                Spacer()
                Button("排除规则…") { showingExclusions = true }
            }
            if exclusionPreferences.rules == nil {
                ContentUnavailableView {
                    Label("排除规则不可用", systemImage: "exclamationmark.circle")
                } description: {
                    Text(CandidateExclusionPreferences.SaveError.unavailable.localizedDescription)
                } actions: {
                    Button("重试读取规则") { _ = exclusionPreferences.reloadRules() }
                }
            } else if let candidates {
                if !candidates.review.report.complete {
                    Label("部分扫描：有项目被跳过、无法测量，或达到扫描上限。", systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.orange)
                }
                CandidateReviewView(
                    session: candidates,
                    excludePath: { path in editExclusions { try $0.addPath(path) } },
                    excludeCategory: { category in editExclusions { $0.setCategory(category, excluded: true) } }
                ).id(candidateSnapshot)
            } else if !busy && candidateRoot == nil {
                ContentUnavailableView("先选择项目根目录", systemImage: "folder", description: Text("例如包含 package.json 或 pyproject.toml 的目录。"))
            } else if !busy && issue == nil {
                ContentUnavailableView("暂无候选扫描结果", systemImage: "doc.text.magnifyingglass", description: Text("点击刷新扫描当前项目。"))
            }
        }
        .sheet(isPresented: $showingExclusions) { CandidateExclusionsView(preferences: exclusionPreferences) }
    }

    private func exclusionsChanged(_ rules: CandidateExclusions?) {
        // The publisher also emits its current value on subscription.
        if let candidateScanRevision, candidateScanRevision != exclusionPreferences.revision {
            stop()
            if visible == .clean && rules != nil {
                issue = "排除规则已更改，已停止扫描。请刷新后重新扫描。"
            }
        }
        guard let rules else { discardCandidates(); return }
        do { try candidates?.applyExclusions(rules) }
        catch {
            discardCandidates()
            if visible == .clean { issue = "无法更新当前审查结果。请刷新后重新扫描。" }
        }
    }

    private func editExclusions(_ edit: (inout CandidateExclusions) throws -> Void) {
        issue = nil
        do {
            try exclusionPreferences.update(edit)
        } catch {
            issue = error.localizedDescription
        }
    }

    private var appsPage: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("搜索名称或 Bundle ID", text: $search).textFieldStyle(.roundedBorder)
                Picker("来源", selection: $source) { ForEach(appSources, id: \.self) { Text($0).tag($0) } }.fixedSize()
                Picker("排序", selection: $ordering) { ForEach(AppOrdering.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.fixedSize()
                Button(reverse ? "降序" : "升序") { reverse.toggle() }.help("大小未知的条目始终排在末尾")
            }
            if apps != nil {
                Text("显示 \(filteredApps.count) 项 · 仅列出 CLI 识别的应用，不含完整 CLI 工具清单").font(.caption).foregroundStyle(.secondary)
                if filteredApps.isEmpty { ContentUnavailableView("没有匹配项", systemImage: "magnifyingglass") }
                else {
                    Table(filteredApps) {
                        TableColumn("名称", value: \.name)
                        TableColumn("Bundle ID", value: \.bundle_id)
                        TableColumn("来源", value: \.source).width(90)
                        TableColumn("大小", value: \.size).width(85)
                    }
                }
            } else if !busy { ContentUnavailableView("暂无应用清单", systemImage: "square.grid.2x2") }
        }
    }

    private func metric(_ name: String, _ value: String, _ detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title.monospacedDigit())
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(14).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
    }

    private func percent(_ value: Double?) -> String { value.map { ($0 / 100).formatted(.percent.precision(.fractionLength(1))) } ?? "未采集" }
    private func bytes(_ value: UInt64) -> String { ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .file) }
    private func scanDescription(_ state: String, _ value: Int64) -> String {
        let size = ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
        switch state { case "complete": return size; case "partial": return "至少 \(size)（部分）"; default: return "未能测量" }
    }
    private func pick(_ url: URL) { report = nil; directory = url; refresh() }
    private func stop() {
        generation = UUID()
        job?.cancel()
        job = nil
        candidateScanRevision = nil
        busy = false
    }

    private func discardCandidates() {
        candidates?.resetSelection()
        candidates = nil
    }

    private func refresh() {
        stop(); issue = nil
        let page = visible, url = directory, project = candidateRoot, ticket = generation
        guard page == .status || page == .apps || (page == .disk && url != nil) || (page == .clean && project != nil) else { return }
        let scanRules: CandidateExclusions?
        if page == .clean {
            discardCandidates()
            guard let rules = exclusionPreferences.reloadRules() else { return }
            scanRules = rules
        } else {
            scanRules = nil
        }
        let scanRevision = exclusionPreferences.revision
        candidateScanRevision = scanRules == nil ? nil : scanRevision
        busy = true
        job = Task {
            defer {
                if generation == ticket {
                    busy = false
                    job = nil
                    candidateScanRevision = nil
                }
            }
            do {
                if page == .clean, let project, let scanRules {
                    try Task.checkCancellation()
                    let hasScope = project.startAccessingSecurityScopedResource()
                    defer { if hasScope { project.stopAccessingSecurityScopedResource() } }
                    let result = try await CandidateScan.scan(project, excluding: scanRules)
                    guard generation == ticket else { return }
                    guard exclusionPreferences.revision == scanRevision else {
                        issue = "扫描期间排除规则已更改。请刷新后重新扫描。"
                        return
                    }
                    candidates = CandidateReviewSession(report: result, exclusions: scanRules)
                    candidateSnapshot = UUID()
                    return
                }
                let cli = try ReadOnlyCLI.locate()
                switch page {
                case .status:
                    let result = try await cli.status()
                    if generation == ticket { snapshot = result }
                case .disk:
                    guard let url else { return }; let result = try await cli.analyze(url)
                    if generation == ticket { report = result }
                case .apps:
                    let result = try await cli.applications()
                    if generation == ticket { apps = result; if !appSources.contains(source) { source = "全部来源" } }
                default: break
                }
            } catch is CancellationError {} catch { if generation == ticket { issue = error.localizedDescription } }
        }
    }
}
