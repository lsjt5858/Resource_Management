import AppKit
import ResourceCore
import SwiftUI
import UniformTypeIdentifiers

@main struct ResourceManagementApp: App {
    var body: some Scene {
        WindowGroup("资源管理") { Dashboard().frame(minWidth: 820, minHeight: 530) }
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
        case .clean: "先做分类扫描和逐项审查，再接可恢复的清理。当前没有删除按钮。"
        case .updates: "待补第三方更新检测、启动项列表和权限保护。当前仅可查看已安装软件。"
        case .ai: "待补缓存、会话及工作树的归属判定；当前不会扫描或修改这些数据。"
        case .tools: "待补菜单栏、系统维护及硬件工具。当前不申请管理员权限。"
        default: ""
        }
    }
}

private struct Dashboard: View {
    @State private var selection: Page? = .status
    @State private var snapshot: Snapshot?
    @State private var report: DiskReport?
    @State private var apps: [InstalledApp]?
    @State private var directory: URL?
    @State private var showingPicker = false
    @State private var search = ""
    @State private var source = "全部来源"
    @State private var reverse = false
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var busy = false
    @State private var issue: String?

    private var visible: Page { selection ?? .status }
    private var appSources: [String] { ["全部来源"] + Set((apps ?? []).map(\.source)).sorted() }
    private var filteredApps: [InstalledApp] {
        (apps ?? []).filter { row in
            (source == "全部来源" || row.source == source) &&
            (search.trimmingCharacters(in: .whitespaces).isEmpty || [row.name, row.bundle_id, row.uninstall_name].contains { $0.localizedCaseInsensitiveContains(search.trimmingCharacters(in: .whitespaces)) })
        }.sorted {
            let comparison = $0.name.localizedStandardCompare($1.name)
            if comparison == .orderedSame { return $0.path < $1.path }
            return reverse ? comparison == .orderedDescending : comparison == .orderedAscending
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("已接入 · 只读") {
                    ForEach([Page.status, .disk, .apps]) { item in Label(item.rawValue, systemImage: item.icon).tag(item) }
                }
                Section("待开发") {
                    ForEach([Page.clean, .updates, .ai, .tools]) { item in Label(item.rawValue, systemImage: item.icon).tag(item) }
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
                    if visible == .disk { Button("选择目录…") { showingPicker = true } }
                    if busy { Button("取消读取") { stop() } }
                    else if visible == .status || visible == .apps || (visible == .disk && directory != nil) {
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
        .onDisappear { stop() }
        .fileImporter(isPresented: $showingPicker, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url): pick(url)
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
                    Text("已统计 \(report.total_files) 个文件").foregroundStyle(.secondary)
                }.font(.callout)
                if let entries = report.entries, !entries.isEmpty {
                    Table(entries.sorted { $0.size == $1.size ? $0.path < $1.path : $0.size > $1.size }) {
                        TableColumn("名称") { entry in
                            if entry.is_dir { Button { pick(URL(fileURLWithPath: entry.path)) } label: { Label(entry.name, systemImage: "folder") }.buttonStyle(.plain).help("进入目录") }
                            else { Label(entry.name, systemImage: "doc") }
                        }
                        TableColumn("占用") { Text(scanDescription($0.scan_status, $0.size)).monospacedDigit() }.width(min: 120, ideal: 150)
                    }
                } else { ContentUnavailableView(report.scan_status == "complete" ? "目录为空" : "没有可读取的条目", systemImage: "folder") }
            }
        } else if !busy { ContentUnavailableView("先选择目录", systemImage: "folder", description: Text("结果按占用排序。部分或无法读取的结果不计作空目录。")) }
    }

    private var appsPage: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("搜索名称或 Bundle ID", text: $search).textFieldStyle(.roundedBorder)
                Picker("来源", selection: $source) { ForEach(appSources, id: \.self) { Text($0).tag($0) } }.fixedSize()
                Button(reverse ? "名称降序" : "名称升序") { reverse.toggle() }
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
    private func stop() { generation = UUID(); job?.cancel(); job = nil; busy = false }

    private func refresh() {
        stop(); issue = nil
        let page = visible, url = directory, ticket = generation
        guard page == .status || page == .apps || (page == .disk && url != nil) else { return }
        busy = true
        job = Task {
            defer { if generation == ticket { busy = false; job = nil } }
            do {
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
