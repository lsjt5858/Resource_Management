import ResourceCore
import SwiftUI
import UniformTypeIdentifiers

/// F028 · 启动项与后台服务清单（只读静态盘点）。
///
/// 固定公共签名：`StartupInventoryPage(preview:scenario:)`。
///
/// - `preview == true`：只渲染内置确定性样例，不读取任何真实目录；样例带
///   「预览样例」标注。`scenario` 决定初始 / 结果 / 空 / 失败四种展示状态。
/// - `preview == false`：进入页面不读取；用户点击按钮后才异步盘点三个固定
///   来源，可取消。配置存在与运行未核验分开呈现；缺席、坏 plist、权限问题、
///   部分读取或过期都如实标注，不会被冒充成完整空清单。
struct StartupInventoryPage: View {
    let preview: Bool
    let scenario: SoftwarePreviewScenario

    @State private var inventory: StartupInventory?
    @State private var busy = false
    @State private var issue: String?
    @State private var cancelled = false
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var panelPresented = false
    @State private var pendingRemoval: StartupItem?
    @StateObject private var scanModel: BundleScanModel
    @StateObject private var actionController: StartupItemActionController

    init(
        preview: Bool,
        scenario: SoftwarePreviewScenario = .initial,
        scanModel: BundleScanModel? = nil,
        actionController: StartupItemActionController? = nil
    ) {
        self.preview = preview
        self.scenario = scenario
        self._scanModel = StateObject(wrappedValue: scanModel ?? BundleScanModel())
        self._actionController = StateObject(wrappedValue: actionController ?? StartupItemActionController.shared)
    }

    /// 预览样例按场景给出；`.initial` 与未读取的生产状态一样保持空。
    internal var sample: StartupInventory? {
        guard preview else { return nil }
        switch scenario {
        case .initial: return nil
        case .result: return Self.sampleResult
        case .empty: return Self.sampleEmpty
        case .failure: return Self.sampleFailure
        }
    }

    /// 包内证据样例：仅 `.result` 场景合成一条，不读取宿主 App。
    internal var sampleBundle: BundleInventory? {
        guard preview else { return nil }
        switch scenario {
        case .result: return Self.sampleBundleResult
        default: return nil
        }
    }

    private var shown: StartupInventory? { inventory ?? sample }
    private var shownBundle: BundleInventory? { scanModel.bundle ?? sampleBundle }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            scopeNote
            if let shown {
                sourceSummary(shown)
                content(shown)
            } else {
                idleBody
            }
            bundleArea
            limitationNote
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .fileImporter(
            isPresented: $panelPresented,
            allowedContentTypes: [.applicationBundle],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { selectBundle(url) }
            case .failure(let error):
                scanModel.issue = error.localizedDescription
            }
        }
        .confirmationDialog(
            "将启动项移到废纸篓？",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingRemoval
        ) { item in
            Button("移到废纸篓", role: .destructive) {
                let outcome = actionController.perform(.remove, on: item)
                pendingRemoval = nil
                if outcome == .completed { refresh() }
            }
            Button("取消", role: .cancel) {
                pendingRemoval = nil
            }
        } message: { item in
            Text("\(item.label ?? item.fileName) 的配置文件会移到废纸篓，并尝试停止当前服务；可从废纸篓恢复。")
        }
        .onDisappear { stop(); scanModel.cancel() }
    }

    private var header: some View {
        HStack {
            Text("启动项与后台服务").font(.headline)
            PlaceholderBadge(text: "待对图")
            if preview { SampleBadge() }
            Spacer()
            if let shown, !preview {
                Text("上次读取：\(shown.readAt.formatted(date: .omitted, time: .standard))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if busy {
                Button("取消读取", action: stop)
            } else {
                Button("读取启动项清单", action: refresh).disabled(preview)
            }
        }
    }

    private var scopeNote: some View {
        Text("盘点 LaunchAgents / LaunchDaemons 中的 plist 配置；仅当前用户 LaunchAgents 支持停用、启用与移到废纸篓，本机与系统服务受限；不执行配置文件引用的程序。")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private var idleBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            if busy {
                ProgressView("正在只读盘点启动项…").controlSize(.small)
            } else if cancelled {
                ContentUnavailableView("已取消启动项读取", systemImage: "stop.circle",
                                       description: Text("未改变任何启动项，可以重新读取。"))
            } else if issue != nil {
                ContentUnavailableView("启动项读取失败", systemImage: "exclamationmark.triangle",
                                       description: Text("没有可展示的清单，可重新读取。"))
            } else {
                ContentUnavailableView(
                    preview ? "预览样例 · 尚未生成清单" : "尚未读取启动项",
                    systemImage: "folder.magnifyingglass",
                    description: Text(preview
                        ? "此为离屏预览状态，不会读取本机目录。"
                        : "点击右上角按钮后开始只读盘点；读取可取消。")
                )
            }
            if let issue {
                Label(issue, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
                    .font(.callout)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private func sourceSummary(_ report: StartupInventory) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(StartupDomain.allCases, id: \.rawValue) { domain in
                if let source = report.sources.first(where: { $0.domain == domain }) {
                    sourceRow(source)
                }
            }
            if !report.complete {
                Text("本次读取不完整：下列限制来自实际读取结果，未按空清单处理。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private func sourceRow(_ source: StartupSourceReport) -> some View {
        HStack(spacing: 8) {
            Text(source.domain.title).font(.subheadline)
            Text(source.rootPath).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Text("\(source.itemCount) 项").font(.caption)
            Text(source.outcome.title)
                .font(.caption)
                .foregroundStyle(source.outcome == .readComplete ? Color.secondary : Color.orange)
        }
    }

    private func content(_ report: StartupInventory) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if report.items.isEmpty {
                if report.complete {
                    ContentUnavailableView("未发现可识别的 plist 配置", systemImage: "doc.plaintext")
                } else {
                    ContentUnavailableView(
                        "读取不完整",
                        systemImage: "exclamationmark.triangle",
                        description: Text("部分来源未能完整读取；这不是空清单，限制见下方来源状态。")
                    )
                }
            } else {
                Table(report.items) {
                    TableColumn("Label") { row in
                        Text(row.label ?? "—").lineLimit(1)
                    }
                    TableColumn("来源") { row in
                        Text(row.domain.title).lineLimit(1)
                    }
                    TableColumn("配置文件") { row in
                        Text(row.fileName).lineLimit(1).font(.caption)
                    }
                    TableColumn("配置状态") { row in
                        Text(row.state.title)
                    }
                    TableColumn("运行状态") { row in
                        Text(row.running.title).foregroundStyle(.secondary)
                    }
                    TableColumn("管理") { row in
                        actionCell(row)
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    private var bundleArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack {
                Text("App 内嵌配置（包内文件证据）").font(.subheadline)
                if let bundleID = shownBundle?.appBundleID {
                    Text(bundleID).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let report = shownBundle {
                    Text("\(report.helpers.count) 项").font(.caption)
                }
                if !preview {
                    Button(scanModel.busy ? "取消读取包内证据" : "选择 App 查看包内证据…", action: toggleBundle)
                }
            }
            if let shownBundle {
                bundleBody(shownBundle)
            } else if scanModel.busy {
                Text("正在只读扫描所选 App 的包内配置…").font(.caption).foregroundStyle(.secondary)
            } else if scanModel.cancelled {
                Text("已取消包内证据读取，可重新选择 App。").font(.caption).foregroundStyle(.secondary)
            } else if let bundleIssue = scanModel.issue {
                Label(bundleIssue, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
                    .font(.callout)
            } else {
                bundleEmptyNote
            }
        }
    }

    private func bundleBody(_ report: BundleInventory) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if report.helpers.isEmpty {
                if report.complete {
                    Text("所选包内未发现文档化位置的 helper 配置。").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("包内读取不完整；这不是空清单，限制见下方说明。")
                        .font(.caption).foregroundStyle(.orange)
                }
            } else {
                Table(report.helpers) {
                    TableColumn("类别") { Text($0.kind.title) }
                    TableColumn("Label") { Text($0.label ?? "—").lineLimit(1) }
                    TableColumn("包内证据") { Text($0.relativePath).lineLimit(1).font(.caption) }
                    TableColumn("配置状态") { Text($0.state.title) }
                    TableColumn("登记状态") { Text($0.registration.title).foregroundStyle(.secondary) }
                    TableColumn("运行状态") { Text($0.running.title).foregroundStyle(.secondary) }
                }
            }
            if !report.complete {
                Text("包内读取不完整：\(report.issues.joined(separator: "；"))")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private var bundleEmptyNote: some View {
        Text("未选择 App 时没有包内证据；第三方是否已在系统登记，公开只读入口无法核验（挂起）。")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private var limitationNote: some View {
        Text("本清单只证明配置文件存在：条目是否已在系统登记、是否在运行均未核验。仅当前用户 LaunchAgents 支持停用、启用与移到废纸篓；本机 LaunchAgents/Daemons 与 Apple、企业或安全相关服务不提供操作，也不读取私人登录项数据库。")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func actionCell(_ row: StartupItem) -> some View {
        let eligibility = actionController.eligibility(for: row)
        let outcome = actionController.outcome(for: row)
        VStack(alignment: .leading, spacing: 2) {
            if preview {
                Text("预览")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                switch eligibility {
                case .restricted(let reason):
                    Text("受限")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help(reason)
                case .allowed:
                    Menu("管理") {
                        Button("停用") {
                            _ = actionController.perform(.disable, on: row)
                        }
                        Button("启用") {
                            _ = actionController.perform(.enable, on: row)
                        }
                        Divider()
                        Button("移到废纸篓", role: .destructive) {
                            pendingRemoval = row
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .accessibilityIdentifier("startup.action.\(row.id)")
                }
            }
            if let outcome {
                Text(outcome.title)
                    .font(.caption2)
                    .foregroundStyle(outcomeColor(outcome))
                    .lineLimit(2)
                    .help(outcome.title)
            }
        }
    }

    private func outcomeColor(_ outcome: StartupItemActionOutcome) -> Color {
        switch outcome {
        case .completed: return .green
        case .failed: return .orange
        case .restricted: return .secondary
        }
    }

    private func refresh() {
        guard !preview else { return }
        stop()
        cancelled = false
        let ticket = generation
        // 刷新时先清空旧结果与提示，避免新一轮读取期间展示上一次的清单。
        inventory = nil
        issue = nil
        busy = true
        job = Task {
            defer {
                if generation == ticket {
                    busy = false
                    job = nil
                }
            }
            do {
                let result = try await StartupInventoryReader.inventory()
                guard generation == ticket else { return }
                inventory = result
            } catch is CancellationError {
                // 取消不留下半成品结果。
            } catch {
                if generation == ticket { issue = error.localizedDescription }
            }
        }
    }

    private func stop() {
        if busy { cancelled = true }
        generation = UUID()
        job?.cancel()
        job = nil
        busy = false
    }

    private func toggleBundle() {
        if scanModel.busy {
            scanModel.cancel()
        } else {
            panelPresented = true
        }
    }

    /// 生产态选定 App 后后台只读扫描；换 App 或取消都会让旧任务结果无法回写。
    @discardableResult
    internal func selectBundle(_ url: URL) -> Task<Void, Never> {
        guard !preview else { return Task {} }
        return scanModel.select(url)
    }

    /// 测试钩子：读取当前已回写的包内结果与忙碌状态。
    internal var bundleResult: BundleInventory? { scanModel.bundle }
    internal var isBundleBusy: Bool { scanModel.busy }
    internal func cancelBundle() { scanModel.cancel() }
}

/// 包内证据扫描的可观察编排：后台调用 core 只读扫描器，用代次保证
/// 换 App / 取消后旧任务结果不回写。
@MainActor
internal final class BundleScanModel: ObservableObject {
    @Published private(set) var bundle: BundleInventory?
    @Published private(set) var busy = false
    @Published private(set) var cancelled = false
    @Published var issue: String?
    private var generation = UUID()
    private var job: Task<Void, Never>?

    @discardableResult
    func select(_ url: URL) -> Task<Void, Never> {
        cancel()
        let ticket = generation
        bundle = nil
        issue = nil
        cancelled = false
        busy = true
        let task = Task { @MainActor in
            guard generation == ticket else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
                if generation == ticket { busy = false; job = nil }
            }
            do {
                let report = try await StartupBundleInventory.scan(appURL: url)
                guard generation == ticket else { return }
                bundle = report
            } catch is CancellationError {
                if generation == ticket { cancelled = true }
            } catch {
                guard generation == ticket else { return }
                issue = error.localizedDescription
            }
        }
        job = task
        return task
    }

    func cancel() {
        if busy { cancelled = true }
        generation = UUID()
        job?.cancel()
        job = nil
        busy = false
    }
}

// MARK: - 离屏预览确定性样例（仅 preview == true 使用）

extension StartupInventoryPage {
    internal static let sampleReadAt = Date(timeIntervalSinceReferenceDate: 0)

    /// 预览样例一律使用隔离示例路径，不指向本机真实目录。
    internal static func sampleRoot(_ domain: StartupDomain) -> String {
        switch domain {
        case .userAgent: "/示例用户/Library/LaunchAgents"
        case .localAgent: "/示例本机/Library/LaunchAgents"
        case .localDaemon: "/示例本机/Library/LaunchDaemons"
        }
    }

    internal static func sampleItem(
        domain: StartupDomain, label: String, file: String, path: String,
        state: StartupItemState
    ) -> StartupItem {
        StartupItem(
            id: domain.rawValue + ":" + path,
            domain: domain,
            label: label,
            fileName: file,
            plistPath: path,
            state: state,
            running: .unverified
        )
    }

    internal static var sampleResult: StartupInventory {
        let items = [
            sampleItem(
                domain: .userAgent, label: "dev.example.preview.editor",
                file: "dev.example.preview.editor.plist",
                path: "/示例用户/Library/LaunchAgents/dev.example.preview.editor.plist",
                state: .configPresent
            ),
            sampleItem(
                domain: .localAgent, label: "dev.example.preview.helper",
                file: "dev.example.preview.helper.plist",
                path: "/示例本机/Library/LaunchAgents/dev.example.preview.helper.plist",
                state: .configPresent
            ),
            sampleItem(
                domain: .localDaemon, label: "dev.example.preview.daemon",
                file: "dev.example.preview.daemon.plist",
                path: "/示例本机/Library/LaunchDaemons/dev.example.preview.daemon.plist",
                state: .configPresent
            )
        ]
        let sources = StartupDomain.allCases.map { domain in
            StartupSourceReport(
                domain: domain,
                rootPath: sampleRoot(domain),
                outcome: .readComplete,
                itemCount: items.filter { $0.domain == domain }.count
            )
        }
        return StartupInventory(items: items, sources: sources, complete: true, readAt: sampleReadAt)
    }

    internal static var sampleEmpty: StartupInventory {
        let sources = StartupDomain.allCases.map { domain in
            StartupSourceReport(
                domain: domain,
                rootPath: sampleRoot(domain),
                outcome: .readComplete,
                itemCount: 0
            )
        }
        return StartupInventory(items: [], sources: sources, complete: true, readAt: sampleReadAt)
    }

    internal static var sampleFailure: StartupInventory {
        let items = [
            sampleItem(
                domain: .userAgent, label: "dev.example.preview.editor",
                file: "dev.example.preview.editor.plist",
                path: "/示例用户/Library/LaunchAgents/dev.example.preview.editor.plist",
                state: .configPresent
            )
        ]
        let sources: [StartupSourceReport] = [
            StartupSourceReport(domain: .userAgent, rootPath: sampleRoot(.userAgent), outcome: .readComplete, itemCount: 1),
            StartupSourceReport(domain: .localAgent, rootPath: sampleRoot(.localAgent), outcome: .unreadable("目录无读取权限"), itemCount: 0),
            StartupSourceReport(domain: .localDaemon, rootPath: sampleRoot(.localDaemon), outcome: .directoryMissing, itemCount: 0)
        ]
        return StartupInventory(items: items, sources: sources, complete: false, readAt: sampleReadAt)
    }

    /// 包内证据合成样例：路径均为隔离示例，不指向本机真实 App。
    internal static var sampleBundleResult: BundleInventory {
        let bundleRoot = URL(fileURLWithPath: "/示例本机/Applications/PreviewEditor.app", isDirectory: true)
        func helper(
            kind: EmbeddedHelperKind, label: String?, file: String, rel: String,
            state: StartupItemState
        ) -> EmbeddedHelper {
            EmbeddedHelper(
                id: bundleRoot.path + "/" + rel,
                kind: kind, label: label, fileName: file,
                relativePath: rel, evidencePath: bundleRoot.path + "/" + rel,
                state: state, registration: .unverified, running: .unverified
            )
        }
        let helpers = [
            helper(
                kind: .launchAgent, label: "dev.example.preview.editor.agent",
                file: "dev.example.preview.editor.agent.plist",
                rel: "Contents/Library/LaunchAgents/dev.example.preview.editor.agent.plist",
                state: .configPresent
            ),
            helper(
                kind: .loginItem, label: "dev.example.preview.helper",
                file: "PreviewHelper.app",
                rel: "Contents/Library/LoginItems/PreviewHelper.app",
                state: .configPresent
            )
        ]
        return BundleInventory(
            appBundleURL: bundleRoot, appBundleID: "dev.example.preview.editor",
            helpers: helpers, complete: true, issues: []
        )
    }
}
