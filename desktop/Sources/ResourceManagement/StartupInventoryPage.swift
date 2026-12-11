import ResourceCore
import SwiftUI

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
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()

    init(preview: Bool, scenario: SoftwarePreviewScenario = .initial) {
        self.preview = preview
        self.scenario = scenario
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

    private var shown: StartupInventory? { inventory ?? sample }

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
            limitationNote
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .onDisappear { stop() }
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
        Text("仅静态盘点 LaunchAgents / LaunchDaemons 中的 plist 配置；不调用 launchctl，不启动、停止或执行任何被引用程序。")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private var idleBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            ContentUnavailableView(
                preview ? "预览样例 · 尚未生成清单" : "尚未读取启动项",
                systemImage: "folder.magnifyingglass",
                description: Text(preview
                    ? "此为离屏预览状态，不会读取本机目录。"
                    : "点击右上角按钮后开始只读盘点；读取可取消。")
            )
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
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    private var limitationNote: some View {
        Text("本清单只证明 plist 配置存在；条目是否在运行未核验。页面不提供启停、禁用或移除入口。")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func refresh() {
        guard !preview else { return }
        stop()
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
}
