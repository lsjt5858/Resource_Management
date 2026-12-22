import AppKit
import ResourceCore
import SwiftUI

/// Disk analysis surface (reference 05). Hosts both wired secondary results:
/// directory contents and ranked largest files. In preview mode the report is
/// the injected `previewDisk` fixture; no folder picker or CLI read runs, but
/// the same buttons remain visible in a disabled state.
struct DashboardDiskPage: View {
    let preview: Bool
    let busy: Bool
    let report: DiskReport?
    let directory: URL?
    let onChooseDirectory: () -> Void
    let onRefresh: () -> Void
    let onStop: () -> Void
    let onPick: (URL) -> Void
    let onReveal: (String, DiskReport) -> Void
    /// F035 · 本次所选根目录（面包屑边界）。 drilling 下钻时保留，新选目录才重置。
    let rootDirectory: URL?
    /// F035 · 当前是否为显式点按进入的机器概览口径；概览不参与目录增长对比。
    let isOverview: Bool
    /// F035 · 显式点按的无参机器概览入口回调；nil 时不显示。
    let onOpenOverview: (() -> Void)?
    var onBackToStart: (() -> Void)? = nil
    /// F040 · 把受控工具目录的项目父目录预选入既有清理审查；不自动清理。
    let onReviewCleanable: (URL) -> Void
    /// F040 · 跳转到既有清理审查页；nil 时不显示入口。
    let onOpenCleanReview: (() -> Void)?
    /// F040 · 命令发送边界注入；生产注入通用粘贴板发送方，测试注入自持粘贴板。
    private let injectedCommandSender: (any DiskCommandSending)?
    private let renderedReportRevision: UUID?
    private let currentReportRevision: (() -> UUID?)?

    @Binding var showLargeFiles: Bool
    @State private var commandFeedback: String?
    /// F035 · 当前就地展开的聚合余量瓦片路径；nil 表示收起。
    @State private var expandedAggregate: String?
    private var systemUsed: UInt64?
    private var unavailable = false
    private var cancelled = false
    private(set) var growth: DirectoryComparisonSession.Result?

    func withGrowth(_ result: DirectoryComparisonSession.Result?) -> Self {
        var page = self
        page.growth = result
        return page
    }

    func withCapacityEvidence(systemUsed: UInt64?, unavailable: Bool, cancelled: Bool) -> Self {
        var page = self
        page.systemUsed = systemUsed
        page.unavailable = unavailable
        page.cancelled = cancelled
        return page
    }

    var capacitySummary: DiskCapacityF039.Summary {
        DiskCapacityF039.summary(report: report, systemUsed: systemUsed, busy: busy, unavailable: unavailable, cancelled: cancelled)
    }

    private var capacityExplanation: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(capacitySummary.systemUsed).monospacedDigit()
            Text(capacitySummary.fileTotal).monospacedDigit()
            Text(capacitySummary.explanation)
                .font(.caption).foregroundStyle(.secondary)
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// 离屏 / 共享 harness 专用：仅决定初始是否落在「占用分布」视图；目录内容、
    /// 最大文件、占用分布三个视图在生产与预览中同样可见。原有参数的标签、
    /// 类型与顺序保持不变。
    var previewShowDistribution: Bool

    /// 离屏 / 共享 harness 专用：仅决定初始是否落在「占用面积图」视图。生产
    /// 环境传入也不预选；预览中该标志不触发任何实际回调。
    var previewShowTreemap: Bool

    @State private var showDistribution: Bool
    @State private var showTreemap: Bool

    private enum LocalView { case directory, largeFiles, distribution, treemap }

    /// 测试可见：当前是否选中分布视图。
    var distributionIsSelected: Bool { showDistribution }
#if DEBUG
    var distributionControlForVerification: ((@escaping () -> Void) -> Void)? = nil
    var didShowDistributionForVerification: (() -> Void)? = nil
#endif

    /// 测试可见：当前是否选中面积图视图。
    var treemapIsSelected: Bool { showTreemap }

    private var localView: LocalView {
        if showTreemap { return .treemap }
        if showDistribution { return .distribution }
        return showLargeFiles ? .largeFiles : .directory
    }

    private var viewBinding: Binding<LocalView> {
        Binding(
            get: { localView },
            set: {
                showTreemap = ($0 == .treemap)
                showDistribution = ($0 == .distribution)
                showLargeFiles = ($0 == .largeFiles)
            }
        )
    }

    init(preview: Bool, busy: Bool, report: DiskReport?, directory: URL?,
         onChooseDirectory: @escaping () -> Void,
         onRefresh: @escaping () -> Void,
         onStop: @escaping () -> Void,
         onPick: @escaping (URL) -> Void,
         onReveal: @escaping (String, DiskReport) -> Void,
         showLargeFiles: Binding<Bool>,
         previewShowDistribution: Bool = false,
         previewShowTreemap: Bool = false,
         currentReportRevision: (() -> UUID?)? = nil,
         rootDirectory: URL? = nil,
         isOverview: Bool = false,
         onOpenOverview: (() -> Void)? = nil,
         onReviewCleanable: @escaping (URL) -> Void = { _ in },
         onOpenCleanReview: (() -> Void)? = nil,
         commandSender: (any DiskCommandSending)? = nil) {
        self.preview = preview
        self.busy = busy
        self.report = report
        self.directory = directory
        self.onChooseDirectory = onChooseDirectory
        self.onRefresh = onRefresh
        self.onStop = onStop
        self.onPick = onPick
        self.onReveal = onReveal
        self.rootDirectory = rootDirectory
        self.isOverview = isOverview
        self.onOpenOverview = onOpenOverview
        self.onReviewCleanable = onReviewCleanable
        self.onOpenCleanReview = onOpenCleanReview
        self.injectedCommandSender = commandSender
        self.renderedReportRevision = currentReportRevision?()
        self.currentReportRevision = currentReportRevision
        self._showLargeFiles = showLargeFiles
        self.previewShowDistribution = previewShowDistribution
        self.previewShowTreemap = previewShowTreemap
        self._showDistribution = State(initialValue: preview && previewShowDistribution)
        self._showTreemap = State(initialValue: (preview && previewShowTreemap) || (!preview && isOverview))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let report {
                reportBody(report)
            } else if busy {
                DashboardHero(page: .disk, note: "") {
                    VStack(spacing: 18) {
                        Text("正在探索文件夹").font(.system(size: 26, weight: .semibold))
                        Label(directory.map { "正在分析 \($0.path)" } ?? "正在读取整盘概览", systemImage: "circle.fill")
                            .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: 620)
                            .help("显示本次请求的根目录，不代表正在读取这个子目录")
                        Button("取消读取", action: onStop).buttonStyle(.link).disabled(preview)
                    }
                    .accessibilityIdentifier("disk.scanning")
                }
            } else if unavailable || cancelled {
                HStack {
                    if let directory {
                        Text(directory.path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    }
                    Spacer()
                    Button("选择目录…", action: onChooseDirectory).disabled(preview)
                    Button("重试", action: onRefresh).disabled(preview)
                }
                capacityExplanation
                if let onBackToStart {
                    Button("返回分析首页", action: onBackToStart).buttonStyle(.link)
                }
                Spacer()
            } else {
                emptyState
            }
        }
        .padding(isOverview ? 14 : 24)
        .onChange(of: isOverview) { _, overview in
            viewBinding.wrappedValue = overview ? .treemap : .directory
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var emptyState: some View {
        DashboardHero(page: .disk, note: "按占用浏览目录与最大文件，找出空间用在哪里。") {
            Button("查看空间去向", action: onOpenOverview ?? onChooseDirectory)
                .buttonStyle(DashboardHeroButtonStyle(sampleAppearance: preview))
                .disabled(preview)
                .help(onOpenOverview == nil ? "选择一个目录进行只读分析" : "读取整盘概览；不会自动删除或修改文件")
        } extras: {
            HStack(spacing: 15) {
                if onOpenOverview != nil {
                    Button("选择目录…", action: onChooseDirectory).buttonStyle(.link).disabled(preview)
                        .help("只读分析指定目录")
                }
                if preview { SampleBadge() }
            }.font(.caption)
        }
    }

    @ViewBuilder private func reportBody(_ report: DiskReport) -> some View {
        if isOverview && (localView == .treemap || localView == .largeFiles) {
            overviewBody(report)
        } else {
            detailedReportBody(report)
        }
    }

    private func overviewBody(_ report: DiskReport) -> some View {
        let rows = (report.entries ?? []).sorted { $0.size == $1.size ? $0.path < $1.path : $0.size > $1.size }
        let tree = DiskTreemap(entries: rows)
        return HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 12) {
                DashboardCenterpiece(page: .disk, diameter: 100)
                    .frame(maxWidth: .infinity).padding(.top, 8)
                Text("\(rows.count) 项 · \(capacitySummary.fileTotal)")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                HStack(spacing: 14) {
                    Button("当前目录") { viewBinding.wrappedValue = .treemap }
                        .foregroundStyle(localView == .treemap ? .primary : .secondary)
                    Button("最大文件") { viewBinding.wrappedValue = .largeFiles }
                        .foregroundStyle(localView == .largeFiles ? .primary : .secondary)
                }.font(.callout.weight(.semibold)).buttonStyle(.plain).padding(.top, 9)
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(rows) { row in
                            Button {
                                if row.is_dir, let child = Self.safeDirectChildURL(path: row.path, report: report) { directoryAction(child)() }
                                else if !row.is_dir { revealAction(row.path, report: report)() }
                            } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: row.is_dir ? "folder" : "doc").foregroundStyle(DashboardTheme.amber)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(row.name).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                                        Text(DashboardFormat.scanDescription(row.scan_status, row.size))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 2)
                                    if row.is_dir { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
                                }.frame(height: 45).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).disabled(preview || busy || !canActOnReport)
                        }
                    }
                }
                Button("目录与其他视图") { viewBinding.wrappedValue = .directory }.buttonStyle(.link).font(.caption)
                if let onBackToStart { Button("分析首页", action: onBackToStart).buttonStyle(.link).font(.caption).disabled(busy) }
            }.frame(width: 222)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 9) {
                    Text("整个磁盘").font(.callout.weight(.semibold))
                    Spacer()
                    Text(capacitySummary.fileTotal).lineLimit(1)
                    Text(capacitySummary.systemUsed).lineLimit(1)
                    if busy { Button("取消读取", action: onStop).disabled(preview) }
                    else {
                        Button(action: onRefresh) { Image(systemName: unavailable ? "arrow.counterclockwise" : "arrow.clockwise") }
                            .buttonStyle(.plain).disabled(preview).accessibilityLabel(unavailable ? "重试" : "刷新")
                    }
                }.font(.caption).foregroundStyle(.secondary).frame(minHeight: 25)
                 .help(capacitySummary.explanation)
                if localView == .largeFiles { largeFiles(report, showsCleanup: false) }
                else if tree.hasMeasuredArea {
                    treemapCanvas(tree, report: report, fillAvailable: true)
                    aggregateMembers(tree, report: report)
                } else {
                    ContentUnavailableView("没有可绘制的实测占用", systemImage: "square.3.stack.3d")
                }
                if localView == .treemap && (tree.excluded.partial > 0 || tree.excluded.unavailable > 0 || tree.excluded.unknown > 0) {
                    Text("面积图只含实测条目；部分或无法读取的项见左侧。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func detailedReportBody(_ report: DiskReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(report.path)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer()
                if preview { SampleBadge() }
                Button("选择目录…", action: onChooseDirectory)
                    .disabled(preview)
                if let onOpenCleanReview, !preview {
                    Button("前往清理审查", action: onOpenCleanReview)
                }
                if !preview {
                    if busy { Button("取消读取", action: onStop) }
                    else { Button(unavailable ? "重试" : "刷新", action: onRefresh) }
                }
            }
            capacityExplanation
            HStack(spacing: 8) {
                if !preview {
                    if let onBackToStart {
                        Button("分析首页", action: onBackToStart).buttonStyle(.link).disabled(busy)
                    }
                    breadcrumb(report)
                }
                if !preview, let parent = parentDirectory {
                    Button("上一级", action: breadcrumbAction(parent)).disabled(busy)
                }
                if let files = report.total_files {
                    Text("已统计 \(files) 个文件").foregroundStyle(.secondary)
                } else if report.scan_status == "complete" {
                    Text("未计入文件").foregroundStyle(.secondary)
                }
                Spacer()
                if let commandFeedback {
                    Text(commandFeedback).font(.caption).foregroundStyle(.secondary)
                }
            }
            .font(.callout)

            if localView == .directory, !preview || growth != nil {
                DirectoryGrowthContent(result: growth, reading: busy, interrupted: unavailable || cancelled,
                                       isComplete: report.scan_status == "complete", initiallyExpanded: preview)
            }

            Picker("视图", selection: viewBinding) {
                Text("目录内容").tag(LocalView.directory)
                Text("最大文件").tag(LocalView.largeFiles)
                Text("占用分布").tag(LocalView.distribution)
                Text("占用面积图").tag(LocalView.treemap)
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 520)
#if DEBUG
            .onAppear {
                let binding = viewBinding
                distributionControlForVerification? { binding.wrappedValue = .distribution }
            }
#endif

            switch localView {
            case .directory: entries(report)
            case .largeFiles: largeFiles(report)
            case .distribution:
                distribution(report)
#if DEBUG
                    .onAppear { didShowDistributionForVerification?() }
#endif
            case .treemap: treemap(report)
            }
        }
    }

    private func largeFiles(_ report: DiskReport, showsCleanup: Bool = true) -> some View {
        let files = report.rankedLargeFiles
        return VStack(alignment: .leading, spacing: 8) {
            Text("按上游返回的扫描范围和占用排序；未返回时不代表不存在大文件。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !showsCleanup {
                Text("整盘概览仅提供只读查看；清理处置请在具体目录分析中使用。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if files.isEmpty {
                ContentUnavailableView(
                    "没有返回大文件",
                    systemImage: "doc",
                    description: Text(report.scan_status == "complete" ? "扫描未找到符合上游条件的文件。" : "本次结果未完整覆盖该目录。")
                )
            } else {
                Table(files) {
                    TableColumn("文件") { row in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.name)
                            Text(row.path).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                    }
                    TableColumn("占用") { Text(DashboardFormat.scanDescription("complete", $0.size)).monospacedDigit() }.width(100)
                    TableColumn("长期未用") { row in LargeFileAgeBadge(status: row.ageStatus()) }.width(140)
                    TableColumn("打开位置") { row in revealButton(row.path, report: report) }.width(120)
                }
                .frame(maxHeight: .infinity)
                if showsCleanup {
                    Divider()
                    CleanupSelectionView(files: files, preview: preview)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func entries(_ report: DiskReport) -> some View {
        let rows = (report.entries ?? []).sorted {
            $0.size == $1.size ? $0.path < $1.path : $0.size > $1.size
        }
        return VStack(alignment: .leading, spacing: 8) {
            if rows.isEmpty {
                ContentUnavailableView(
                    report.scan_status == "complete" ? "目录为空" : "没有可读取的条目",
                    systemImage: "folder"
                )
            } else {
                Table(rows) {
                    TableColumn("名称") { entry in
                        if entry.is_dir {
                            Button(action: directoryAction(URL(fileURLWithPath: entry.path))) {
                                Label(entry.name, systemImage: "folder")
                            }
                            .buttonStyle(.plain)
                            .disabled(preview)
                            .help("进入目录")
                        } else {
                            Label(entry.name, systemImage: "doc")
                        }
                    }
                    TableColumn("占用") {
                        Text(DashboardFormat.scanDescription($0.scan_status, $0.size)).monospacedDigit()
                    }
                    .width(min: 120, ideal: 150)
                    TableColumn("打开位置") { row in
                        VStack(alignment: .leading, spacing: 4) {
                            revealButton(row.path, report: report)
                            if row.is_dir {
                                commandButton(row.path, report: report)
                                if cleanableReviewParent(row, report: report) != nil {
                                    reviewCleanableButton(row, report: report)
                                }
                            }
                        }
                    }.width(170)
                }
                .frame(maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Treemap (F035)

    private func treemap(_ report: DiskReport) -> some View {
        let tree = DiskTreemap(entries: report.entries ?? [])
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("占用面积图").font(.callout)
                TreemapPendingBadge()
            }

            Text("面积只绘制本次返回、可核验且实测占用 >0 的直接条目；0 B 实测、部分读取（下界）、不可用与未知条目单列提示，不拼入面积，也不代表整盘占用。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 16) {
                distributionStat(title: "实测合计",
                                 value: tree.hasMeasuredArea
                                    ? (tree.measuredBytesSaturated ? "超出可显示范围" : DashboardFormat.bytes(tree.measuredBytes))
                                    : "未能测量",
                                 detail: "\(tree.tiles.count) 个瓦片")
                distributionStat(title: "0 B 实测", value: "\(tree.excluded.zeroMeasured)", detail: "报告占用为零")
                distributionStat(title: "部分（下界）", value: "\(tree.excluded.partial)",
                                 detail: DashboardFormat.partialAggregateDescription(
                                     partialCount: tree.excluded.partial,
                                     lowerBoundBytes: tree.excluded.partialLowerBoundBytes))
                distributionStat(title: "不可用", value: "\(tree.excluded.unavailable)", detail: "未测得占用")
                distributionStat(title: "状态未知", value: "\(tree.excluded.unknown)", detail: "不计作 0")
            }

            if !tree.hasMeasuredArea {
                ContentUnavailableView(
                    "没有可绘制的实测占用",
                    systemImage: "square.3.stack.3d",
                    description: Text("本次结果缺少 complete 且占用 >0 的条目；部分或不可用结果不暗示覆盖整盘。")
                )
            } else {
                treemapCanvas(tree, report: report)
                aggregateMembers(tree, report: report)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func treemapCanvas(_ tree: DiskTreemap, report: DiskReport, fillAvailable: Bool = false) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                ForEach(Array(tree.tiles.enumerated()), id: \.element.id) { index, tile in
                    treemapTile(tile, index: index, count: tree.tiles.count, size: geo.size, report: report, centered: fillAvailable)
                }
            }
        }
        .frame(height: fillAvailable ? nil : 320)
        .frame(maxHeight: fillAvailable ? .infinity : nil)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private func treemapTile(_ tile: DiskTreemap.Tile, index: Int, count: Int, size: CGSize, report: DiskReport, centered: Bool) -> some View {
        let rect = tile.rect
        let frame = CGRect(
            x: rect.x * size.width,
            y: rect.y * size.height,
            width: max(0, rect.width * size.width),
            height: max(0, rect.height * size.height)
        )
        let label = VStack(alignment: centered ? .center : .leading, spacing: 3) {
            HStack(spacing: 6) {
                if centered { Image(systemName: tile.isDirectory ? "folder" : "doc").accessibilityHidden(true) }
                Text(tile.name).lineLimit(1).truncationMode(.middle)
            }.font(centered ? .callout.weight(.semibold) : .callout)
            if !centered || frame.height > 50 {
                Text(tile.bytesSaturated ? "超出可显示范围" : DashboardFormat.bytes(tile.bytes))
                    .font(.caption).monospacedDigit()
            }
        }
        .padding(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: centered ? .center : .topLeading)
        .contentShape(Rectangle())
        Group {
            if tile.isDirectory, !tile.isAggregate {
                // 只允许进入当前报告的直接目录；校验在点击时完成，渲染阶段不访问磁盘。
                Button { treemapPick(tile, report: report) } label: { label }
                    .buttonStyle(.plain)
                    .disabled(preview)
                    .help("进入目录")
            } else if tile.isAggregate {
                // 聚合余量瓦片：同页展开/收起被并入的成员明细；不因展开补扫。
                Button {
                    expandedAggregate = Self.nextAggregatePath(current: expandedAggregate, tile: tile)
                } label: { label }
                .buttonStyle(.plain)
                .disabled(preview)
                .help(expandedAggregate == tile.path ? "收起其余成员" : "展开其余成员")
            } else {
                label
            }
        }
        .frame(width: max(0, frame.width - (centered ? 4 : 0)), height: max(0, frame.height - (centered ? 4 : 0)))
        .background(centered ? Self.overviewTileColors[index % Self.overviewTileColors.count] : Self.tileColor(index: index, count: count).opacity(0.9))
        .clipShape(RoundedRectangle(cornerRadius: centered ? 8 : 3))
        .overlay { if !centered { RoundedRectangle(cornerRadius: 3).strokeBorder(.black.opacity(0.15)) } }
        .position(x: frame.midX, y: frame.midY)
    }

    /// 点击时校验：绝对路径、无 `..` 穿越、命中当前报告的目录条目；普通目录
    /// 报告还要求词法父目录等于报告根，概览报告（根为 `/`）允许下钻其已列出的
    /// 嵌套条目（如 Home、User Library 与缓存洞察），但必须通过 `verifiedDirectoryURL`
    /// 确认原始路径不是符号链接、解析后仍在报告范围内且存在为目录。渲染阶段不调用本方法。
    /// internal 仅供离屏契约测试复用，不对外暴露。
    static func safeDirectChildURL(path: String, report: DiskReport) -> URL? {
        guard path.hasPrefix("/"), report.path.hasPrefix("/"),
              !path.utf8.contains(0), !report.path.utf8.contains(0) else { return nil }
        // Check raw path components before URL normalization.
        guard !path.utf8.split(separator: 47).contains(where: { $0.elementsEqual([46, 46]) }),
              !report.path.utf8.split(separator: 47).contains(where: { $0.elementsEqual([46, 46]) }) else { return nil }

        if report.overview == true {
            return report.verifiedDirectoryURL(for: path)
        }

        let root = URL(fileURLWithPath: report.path)
        let rootPath = root.standardizedFileURL.path
        let candidate = URL(fileURLWithPath: path)
        let parent = candidate.deletingLastPathComponent().standardizedFileURL.path
        // 词法父目录必须就是报告根，后代路径（如 /root/a/b）不允许下钻。
        guard parent == rootPath else { return nil }

        guard let entry = report.entries?.first(where: { $0.is_dir && $0.path == path }) else { return nil }

        guard let resolved = report.revealURL(for: path),
              resolved.deletingLastPathComponent().standardizedFileURL.path == root.resolvingSymlinksInPath().standardizedFileURL.path else { return nil }
        // CLI marks symlinks by appending " →" to the actual name. An ordinary
        // reported directory must not silently redirect to another sibling.
        let name = candidate.lastPathComponent
        guard entry.name == name + " →" || resolved.lastPathComponent.utf8.elementsEqual(name.utf8) else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        return resolved
    }

    func treemapPick(_ tile: DiskTreemap.Tile, report: DiskReport) {
        guard canActOnReport,
              let url = Self.safeDirectChildURL(path: tile.path, report: report) else { return }
        onPick(url)
    }

    /// 聚合余量就地展开：成员取自本次报告已返回的直接条目，不递归、不补扫。
    /// 目录成员复用与面积图瓦片相同的直接子级守卫；文件只展示，不下钻。
    @ViewBuilder
    private func aggregateMembers(_ tree: DiskTreemap, report: DiskReport) -> some View {
        if let expanded = expandedAggregate,
           let aggregate = tree.tiles.first(where: \.isAggregate),
           aggregate.path == expanded,
           !tree.hiddenMembers.isEmpty {
            let members = tree.hiddenMembers
            VStack(alignment: .leading, spacing: 6) {
                Text("其余 \(members.count) 项（按占用降序）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Table(members) {
                    TableColumn("名称") { member in
                        if member.isDirectory {
                            Button { aggregateMemberPick(member, report: report) } label: {
                                Label(member.name, systemImage: "folder")
                            }
                            .buttonStyle(.plain)
                            .disabled(preview)
                            .help("进入目录")
                        } else {
                            Label(member.name, systemImage: "doc")
                        }
                    }
                    TableColumn("占用") {
                        Text(DashboardFormat.bytes($0.bytes)).monospacedDigit()
                    }.width(120)
                }
                .frame(maxHeight: 180)
            }
        }
    }

    /// internal 仅供离屏契约测试复用：展开成员中的目录走直接子级守卫。
    func aggregateMemberPick(_ member: DiskTreemap.HiddenMember, report: DiskReport) {
        guard canActOnReport,
              let url = Self.safeDirectChildURL(path: member.path, report: report) else { return }
        onPick(url)
    }

    /// internal 仅供离屏契约测试复用：纯函数计算展开/收起后的路径，不依赖离屏状态持久化。
    static func nextAggregatePath(current: String?, tile: DiskTreemap.Tile) -> String? {
        current == tile.path ? nil : tile.path
    }

    private static let overviewTileColors = [0xa7836f, 0xb18045, 0xb96345, 0xa8764d, 0x9a8978].map { DashboardTheme.color(UInt32($0)) }

    private static func tileColor(index: Int, count: Int) -> Color {
        let hue = count > 1 ? Double(index) / Double(count - 1) : 0.08
        return Color(hue: hue, saturation: 0.5, brightness: 0.72)
    }

    /// 面积图样式待对照设计图；仅出现在面积图面板，不影响目录列表。
    private struct TreemapPendingBadge: View {
        var body: some View {
            Text("待对图")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(EdgeInsets(top: 3, leading: 8, bottom: 3, trailing: 8))
                .background(Capsule().strokeBorder(.secondary.opacity(0.35)))
                .accessibilityLabel("面积图样式待对照设计图")
        }
    }

    // MARK: - Distribution (F037)

    private func distribution(_ report: DiskReport) -> some View {
        let distribution = DiskDistribution(entries: report.entries ?? [])
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("仅按本次结果的直接条目分组；未递归子目录、未扩大扫描。目录占用为 CLI 汇总，不统计其内部文件；文件类型按扩展名推断。修改时间不等于最近使用时间；未携带 modified_at 的条目归为未提供。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 16) {
                    distributionStat(title: "完整条目", value: "\(distribution.complete.count)", detail: Self.measuredDescription(distribution.complete.isEmpty ? nil : distribution.measuredBytes))
                    distributionStat(title: "部分测得（下界）", value: "\(distribution.partial.count)", detail: DashboardFormat.partialAggregateDescription(partialCount: distribution.partial.count, lowerBoundBytes: distribution.partialLowerBoundBytes))
                    distributionStat(title: "不可用", value: "\(distribution.unavailable.count)", detail: "未测得占用")
                    distributionStat(title: "状态未知", value: "\(distribution.unknown.count)", detail: "不计作 0")
                }

                HStack(alignment: .top, spacing: 16) {
                    bucketTable(distribution)
                    extensionTable(distribution)
                }
                DiskFileFamilySection(distribution: distribution)

                if report.scan_status != "complete" {
                    Text("目录结果不完整；以下只覆盖本次返回的条目。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                mtimeTable(distribution)

                measurementExceptions(distribution)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func distributionStat(title: String, value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline).monospacedDigit()
            Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    private func bucketTable(_ distribution: DiskDistribution) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("大小区间（仅完整条目，互斥）").font(.callout)
            Table(distribution.sizeBuckets) {
                TableColumn("区间") { Text($0.label) }
                TableColumn("条目") { Text("\($0.count)").monospacedDigit() }.width(60)
                TableColumn("实测占用") { Text(Self.measuredDescription($0.count == 0 ? nil : $0.bytes)).monospacedDigit() }.width(120)
            }
            .frame(height: 235)
        }
    }

    private func extensionTable(_ distribution: DiskDistribution) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("文件类型（按扩展名推断）").font(.callout)
            let hasMeasuredDirectory = distribution.complete.contains(where: \.isDirectory)
            let hasMeasuredFile = distribution.complete.contains { !$0.isDirectory }
            Text("目录 \(distribution.directoryCount) 项 · 已测 \(Self.measuredDescription(hasMeasuredDirectory ? distribution.directoryMeasuredBytes : nil))；文件 \(distribution.fileCount) 项 · 已测 \(Self.measuredDescription(hasMeasuredFile ? distribution.fileMeasuredBytes : nil))")
                .font(.caption)
                .foregroundStyle(.secondary)
            if distribution.extensionGroups.isEmpty {
                ContentUnavailableView("没有文件条目", systemImage: "doc")
            } else {
                Table(distribution.extensionGroups) {
                    TableColumn("扩展名") { Text($0.extensionHint) }
                    TableColumn("文件数") { Text("\($0.count)").monospacedDigit() }.width(70)
                    TableColumn("实测占用") { Text($0.measuredBytes.map { DashboardFormat.bytes($0) } ?? "未能测量").monospacedDigit() }.width(120)
                }
                .frame(height: 205)
            }
        }
    }

    private func mtimeTable(_ distribution: DiskDistribution) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("修改时间分布（修改时间，非最近使用）").font(.callout)
            if !distribution.mtimeCollected {
                Text("本次结果未携带可核验的修改时间。").font(.caption).foregroundStyle(.secondary)
            }
            Table(distribution.mtimeBuckets) {
                TableColumn("分组") { Text($0.label) }
                TableColumn("条目") { Text("\($0.count)").monospacedDigit() }.width(70)
            }
            .frame(height: 215)
        }
    }

    private func measurementExceptions(_ distribution: DiskDistribution) -> some View {
        let rows = distribution.partial + distribution.unavailable + distribution.unknown
        return VStack(alignment: .leading, spacing: 6) {
            Text("部分 / 不可用 / 未知条目（不纳入精确分桶）").font(.callout)
            if rows.isEmpty {
                Text("本次结果没有部分测得或不可用的条目。").font(.caption).foregroundStyle(.secondary)
            } else {
                Table(rows) {
                    TableColumn("名称") { Text($0.name).lineLimit(1).truncationMode(.middle) }
                    TableColumn("类型") { Text($0.isDirectory ? "目录" : "文件") }.width(60)
                    TableColumn("状态") { Text(Self.statusLabel($0.measurement)) }.width(110)
                    TableColumn("占用") { Text(Self.sizeDescription($0)).monospacedDigit() }.width(140)
                    TableColumn("修改时间") { Text(Self.mtimeDescription($0)).monospacedDigit() }.width(120)
                }
                .frame(height: 150)
            }
        }
    }

    private static func statusLabel(_ measurement: DiskDistribution.Measurement) -> String {
        switch measurement {
        case .complete: "完整"
        case .partial: "部分（下界）"
        case .unavailable: "不可用"
        case .unknown: "未知"
        }
    }

    private static func measuredDescription(_ bytes: UInt64?) -> String {
        guard let bytes else { return "未能测量" }
        if bytes == 0 { return "0 B" }
        if bytes > UInt64(Int64.max) { return "超出显示范围" }
        return DashboardFormat.bytes(bytes)
    }

    private static func sizeDescription(_ entry: DiskDistribution.ClassifiedEntry) -> String {
        switch entry.measurement {
        case .partial:
            // classify 保证非 nil 的 partial 下界必 >0；缺正下界时归到同一未核实文案。
            guard let size = entry.size, size > 0 else { return "扫描不完整，大小未核实" }
            return "至少 \(DashboardFormat.bytes(UInt64(clamping: size)))"
        case .complete:
            guard let size = entry.size, size >= 0 else { return "未能测量" }
            return DashboardFormat.bytes(UInt64(clamping: size))
        default:
            return "未能测量"
        }
    }

    private static func mtimeDescription(_ entry: DiskDistribution.ClassifiedEntry) -> String {
        switch entry.mtimeStatus {
        case .measured(let date):
            return date.formatted(date: .abbreviated, time: .omitted)
        case .abnormal(let date):
            return "异常 " + date.formatted(date: .abbreviated, time: .omitted)
        case .unparseable:
            return "无法解析"
        case .missing:
            return "未提供"
        }
    }

    func directoryAction(_ url: URL) -> () -> Void {
        { if canActOnReport { onPick(url) } }
    }

    func revealAction(_ path: String, report: DiskReport) -> () -> Void {
        { if canActOnReport { onReveal(path, report) } }
    }

    private var canActOnReport: Bool {
        guard !preview, let renderedReportRevision else { return false }
        return renderedReportRevision == currentReportRevision?()
    }

    private func revealButton(_ path: String, report: DiskReport) -> some View {
        Button("在访达显示", action: revealAction(path, report: report))
            .buttonStyle(.link)
            .disabled(preview)
    }

    // MARK: - F035 · Breadcrumb

    private var parentDirectory: URL? {
        guard !isOverview, let directory, let rootDirectory else { return nil }
        let segments = DiskBreadcrumb.segments(root: rootDirectory, current: directory)
        guard segments.count > 1 else { return nil }
        return segments[segments.count - 2].url
    }

    private func breadcrumb(_ report: DiskReport) -> some View {
        let current = directory ?? URL(fileURLWithPath: report.path)
        let segments = DiskBreadcrumb.segments(root: rootDirectory, current: current)
        return HStack(spacing: 4) {
            ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                if index > 0 { Text("/").foregroundStyle(.secondary) }
                if segment.isCurrent {
                    Text(segment.label).font(.callout)
                } else {
                    Button(segment.label, action: breadcrumbAction(segment.url))
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("返回 \(segment.path)")
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// 面包屑上溯：代次守卫 + 祖先/边界/存在性复核通过后才复用既有 `onPick` 重新扫描。
    /// internal 仅供离屏契约测试复用，不对外暴露。
    func breadcrumbAction(_ target: URL) -> () -> Void {
        {
            guard canActOnReport, let report else { return }
            let current = directory ?? URL(fileURLWithPath: report.path)
            guard let resolved = DiskBreadcrumb.ancestorTarget(
                current: current, candidate: target, root: rootDirectory
            ) else { return }
            onPick(resolved)
        }
    }

    // MARK: - F040 · Read-only command copy

    /// 仅这些现有 CandidateScan 规则覆盖的受控工具目录提供审查入口；其他 cleanable
    /// 目录不冒充有专属处理命令。
    private static let cleanableReviewNames: Set<String> = [
        "node_modules", ".next", ".pytest_cache", ".mypy_cache", ".ruff_cache"
    ]

    private func showsCleanableReview(_ entry: DiskReport.Entry) -> Bool {
        guard entry.is_dir, entry.cleanable else { return false }
        return Self.cleanableReviewNames.contains(URL(fileURLWithPath: entry.path).lastPathComponent)
    }

    private func commandButton(_ path: String, report: DiskReport) -> some View {
        Button("复制命令", action: copyCommandAction(path, report: report))
            .buttonStyle(.link)
            .disabled(preview)
            .help("复制只读分析命令；只复制，不运行")
    }

    func copyCommandAction(_ path: String, report: DiskReport) -> () -> Void {
        { copyCommand(path, report: report) }
    }

    /// 复制前重新核验：目标必须是本次报告列出的目录，解析后仍是磁盘目录，
    /// 未被文件/符号链接换掉，且仍在扫描范围内；命令目标与复核目标同一路径，
    /// 不另起词法拼装。命令只经注入发送方写入，不执行、不打开访达。
    /// 发送方缺省时才回退通用粘贴板（生产路径）。internal 仅供离屏契约测试复用。
    func copyCommand(_ path: String, report: DiskReport) {
        commandFeedback = nil
        guard canActOnReport else { return }
        guard report.verifiedDirectoryURL(for: path) != nil,
              let command = DiskReadOnlyCommand.analyzeCommand(for: path) else {
            commandFeedback = "项目已移动、不可访问，或不在当前扫描目录内。请刷新后重试。"
            return
        }
        let sender = injectedCommandSender ?? DiskCommandPasteboardSender(pasteboard: .general)
        commandFeedback = sender.copy(command) ? "命令已复制（仅复制，未运行）" : "无法复制命令，请重试。"
    }

    private func reviewCleanableButton(_ entry: DiskReport.Entry, report: DiskReport) -> some View {
        Button("前往清理审查", action: reviewCleanableAction(entry, report: report))
            .buttonStyle(.link)
            .disabled(preview)
            .help("把项目父目录预选入只读审查；不自动清理、不默认选中候选")
    }

    func reviewCleanableAction(_ entry: DiskReport.Entry, report: DiskReport) -> () -> Void {
        { reviewCleanable(entry, report: report) }
    }

    /// 进入审查前复核：仍是本次报告列出的直接目录、非链接置换、解析后仍在范围内，
    /// 且项目父目录存在现有规则认可的正规标记文件。通过后只把项目父目录交给既有
    /// 审查页预选；不运行清理、不选默认候选。
    func cleanableReviewParent(_ entry: DiskReport.Entry, report: DiskReport) -> URL? {
        guard canActOnReport, showsCleanableReview(entry),
              Self.safeDirectChildURL(path: entry.path, report: report) != nil,
              let resolved = report.verifiedDirectoryURL(for: entry.path) else { return nil }
        let parent = resolved.deletingLastPathComponent()
        guard CandidateScan.projectMarkerExists(
            forDirectoryNamed: resolved.lastPathComponent, at: parent
        ) else { return nil }
        return parent
    }

    private func reviewCleanable(_ entry: DiskReport.Entry, report: DiskReport) {
        guard let parent = cleanableReviewParent(entry, report: report) else { return }
        onReviewCleanable(parent)
    }
}
