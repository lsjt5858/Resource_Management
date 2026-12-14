import AppKit
import ResourceCore
import SwiftUI

@MainActor
final class CandidateReviewSession: ObservableObject {
    @Published var review: CandidateReview
    @Published private(set) var selectionRevision = UUID()
    private var appliedExclusions: CandidateExclusions
    let scannedWithRules: Bool

    init(report: CandidateScan.Report, exclusions: CandidateExclusions) {
        review = CandidateReview(report: report, exclusions: exclusions)
        appliedExclusions = exclusions
        scannedWithRules = !exclusions.paths.isEmpty || !exclusions.categories.isEmpty
    }

    func resetSelection() {
        // A sheet can still hold this session while it is being dismissed.
        selectionRevision = UUID()
        if !review.selected.isEmpty { review.apply(.none) }
    }

    // MARK: F002 页面控制（推荐 / 全选 / 取消 / 按类 / 单项）
    // The buttons below and the offscreen verification drive the same entry
    // points; every action only edits this snapshot's selection and never
    // authorizes a file operation.

    /// 推荐审查：恢复本次完整扫描中的推荐（测试/检查缓存）项。
    func applyRecommended() { review.apply(.recommended) }

    /// 全选可审查项：选中所有未触发保留条件的可见候选；受保护项不进入。
    func selectAllReviewable() { review.apply(.all) }

    /// 取消全选：清空本次快照的选择。
    func clearSelection() { review.apply(.none) }

    /// 选中本类：并入该类别下的可审查项（同类受保护项剔除）。
    func selectCategory(_ category: CandidateScan.Category) { review.apply(.category(category)) }

    /// 单项勾选 / 取消；受保护项与未知 id 静默无操作。
    func setItem(withID id: String, selected enabled: Bool) { review.set(id, selected: enabled) }

    func applyExclusions(_ rules: CandidateExclusions) throws {
        // A revoked rule can reveal newly measured items only in a fresh report.
        var effective = appliedExclusions
        for path in rules.paths where !effective.paths.contains(path) {
            try effective.addPath(path)
        }
        for category in rules.categories { effective.setCategory(category, excluded: true) }
        guard effective != appliedExclusions else { return }
        appliedExclusions = effective
        review.updateExclusions(effective)
    }
}

struct CandidateReviewView: View {
    private struct SummaryPresentation: Identifiable {
        let id = UUID()
        let selectionRevision: UUID
    }

    @ObservedObject var session: CandidateReviewSession
    let excludePath: (String) -> Void
    let excludeCategory: (CandidateScan.Category) -> Void
    @State private var details: CandidateScan.Item?
    @State private var summary: SummaryPresentation?

    private var review: CandidateReview { session.review }

    private var reviewList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("推荐审查") { session.applyRecommended() }
                    .help("只选择本次完整扫描中未触发保留条件的测试或检查缓存")
                Button("全选可审查项") { session.selectAllReviewable() }
                Button("取消全选") { session.clearSelection() }
                    .disabled(review.selected.isEmpty)
                Spacer()
                Button("查看已选（\(review.selected.count)）") {
                    summary = SummaryPresentation(selectionRevision: session.selectionRevision)
                }.disabled(review.selected.isEmpty)
            }
            List {
                ForEach(CandidateScan.Category.allCases, id: \.self) { category in
                    let items = review.visibleItems.filter { $0.category == category }
                    if !items.isEmpty {
                        Section {
                            ForEach(items) { item in row(item) }
                        } header: {
                            HStack {
                                Text(category.rawValue)
                                Spacer()
                                Button("选中本类") { session.selectCategory(category) }
                                    .buttonStyle(.borderless)
                                    .disabled(items.allSatisfy { review.risk(for: $0) == .protected })
                                Button("排除此类") { excludeCategory(category) }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("排除类别：\(category.rawValue)")
                            }
                        }
                    }
                }
            }.listStyle(.inset)
            Text("占用只检查本次可见的当前用户进程；Git 跟踪以本次索引为准。刷新后需重新勾选，估算占用不代表可释放空间。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    var body: some View {
        Group {
            if review.visibleItems.isEmpty {
                emptyReview
            } else {
                reviewList
            }
        }
        .onChange(of: review.visibleItems.map(\.id)) { _, ids in
            if let details, !ids.contains(details.id) { self.details = nil }
        }
        .onChange(of: session.selectionRevision) { _, _ in summary = nil }
        .sheet(item: $details) { detail in
            CandidateDetailView(detail: detail, review: review) { details = nil }
        }
        .sheet(item: $summary) { presentation in
            CandidateReviewSummaryView(session: session, selectionRevision: presentation.selectionRevision)
        }
    }

    private var emptyReview: some View {
        let filtered = session.scannedWithRules || !review.report.items.isEmpty
        let title = if !review.report.items.isEmpty {
            "本次候选项已全部排除"
        } else if session.scannedWithRules {
            "按排除规则扫描后未发现候选项"
        } else {
            review.report.complete ? "未发现已支持的候选项" : "没有可展示的候选项"
        }
        return ContentUnavailableView(
            title,
            systemImage: "doc.text.magnifyingglass",
            description: Text(filtered ? "可在「排除规则…」中调整规则，刷新后重新查找。" : "只覆盖带对应项目标记的依赖、构建产物和测试缓存。")
        )
    }

    private func row(_ item: CandidateScan.Item) -> some View {
        let risk = review.risk(for: item)
        return HStack(alignment: .top, spacing: 10) {
            Toggle("选择 \(item.url.lastPathComponent) 供审查", isOn: Binding(
                get: { review.selected.contains(item.id) }, set: { session.setItem(withID: item.id, selected: $0) }
            )).toggleStyle(.checkbox).labelsHidden().disabled(risk == .protected)
                .accessibilityLabel("选择 \(item.url.lastPathComponent) 供审查")
            VStack(alignment: .leading, spacing: 3) {
                Text(item.url.lastPathComponent).font(.headline)
                Text(item.url.path).font(.caption).lineLimit(2).textSelection(.enabled)
                Text(risk.rawValue).font(.caption)
                    .foregroundStyle(risk == .protected ? Color.orange : Color.secondary)
                    .help(review.retentionNote(for: item))
            }
            Spacer()
            Text(size(item)).monospacedDigit()
            Button("详情") { details = item }.buttonStyle(.borderless)
                .accessibilityLabel("\(item.url.lastPathComponent) 的详情")
            Button("排除此路径") { excludePath(item.url.path) }.buttonStyle(.borderless)
                .accessibilityLabel("排除此路径：\(item.url.path)")
        }.padding(.vertical, 4)
    }
}

struct CandidateDetailView: View {
    let detail: CandidateScan.Item
    let review: CandidateReview
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(detail.url.lastPathComponent).font(.title2)
            Text(review.risk(for: detail).rawValue).font(.headline)
            Text(detail.url.path).textSelection(.enabled)
            Text("识别依据：\(detail.reason)")
            Text("检测到：\(detail.matchedMarkers.joined(separator: "、"))")
            Text("测量：\(size(detail))")
            Text("进程占用：\(detail.evidence.openHandles.description)")
            Text("Git 跟踪：\(detail.evidence.gitTracking.description)")
            ForEach(CandidateScan.Limitation.allCases.filter { detail.limitations.contains($0) }, id: \.self) { limit in
                Label(limit.rawValue, systemImage: "exclamationmark.circle")
            }
            Text(detail.complete && review.risk(for: detail) == .protected
                 ? "本次不加入待审查清单。条件变化后可刷新。"
                 : review.retentionNote(for: detail))
                .foregroundStyle(.secondary)
            HStack { Spacer(); Button("关闭", action: close).keyboardShortcut(.defaultAction) }
        }.padding(24).frame(minWidth: 430, idealWidth: 530)
    }
}

struct CandidateReviewSummaryView: View {
    @ObservedObject var session: CandidateReviewSession
    let selectionRevision: UUID
    private let injectedSender: (any CandidateReviewMarkdownSending)?
    @Environment(\.dismiss) private var dismiss
    @State private var copyFeedback: (selection: Set<String>, succeeded: Bool)?

    init(session: CandidateReviewSession, selectionRevision: UUID,
         sender: (any CandidateReviewMarkdownSending)? = nil) {
        self.session = session
        self.selectionRevision = selectionRevision
        self.injectedSender = sender
    }

    var body: some View {
        let review = session.review
        let isCurrent = session.selectionRevision == selectionRevision
        let items = isCurrent ? review.selectedItems : []
        let estimatedBytes = isCurrent ? review.selectedEstimatedBytes : 0
        VStack(alignment: .leading, spacing: 12) {
            Text("已选审查清单").font(.title2)
            Text("共 \(items.count) 项 · 估算占用 \(estimatedBytes.map(format) ?? "无法汇总")")
            Text("仅供核对。不对硬链接或 APFS 共享块去重，不代表可释放空间，此窗口不会修改文件。")
                .font(.callout).foregroundStyle(.secondary)
            Text("Markdown 清单包含本机路径，复制内容仅写入本机剪贴板。")
                .font(.callout).foregroundStyle(.secondary)
            List(items) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.url.lastPathComponent).font(.headline)
                    Text(item.url.path).textSelection(.enabled)
                    Text("\(review.risk(for: item).rawValue) · \(size(item))").font(.caption).foregroundStyle(.secondary)
                    Text("\(item.evidence.openHandles.description)；\(item.evidence.gitTracking.description)")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("复制 Markdown", action: { exportSelectedMarkdown() }).disabled(items.isEmpty)
                if isCurrent, let copyFeedback, copyFeedback.selection == review.selected {
                    Text(copyFeedback.succeeded ? "已复制到本机剪贴板。" : "复制失败，请重试。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("返回审查") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(minWidth: 450, minHeight: 330)
        .onChange(of: review.selected) { _, selection in
            if copyFeedback?.selection != selection { copyFeedback = nil }
        }
    }

    /// Runs the summary sheet's copy action through its injected or local
    /// sender. Exposed for offscreen verification of the real page callback;
    /// it still only writes review Markdown and never authorizes removal or an
    /// external send.
    @MainActor
    @discardableResult
    func exportSelectedMarkdown() -> CandidateReviewCopyOutcome {
        guard session.selectionRevision == selectionRevision else {
            // The session was reset, rescanned or dismissed after this sheet
            // was presented: a stale callback must not write the pasteboard.
            copyFeedback = nil
            return .nothingToCopy
        }
        // No clipboard access for an empty or now-ineligible selection.
        guard let markdown = session.review.markdownForSelectedItems() else {
            copyFeedback = nil
            return .nothingToCopy
        }
        let sender = injectedSender ?? CandidateReviewMarkdownPasteboardSender(pasteboard: .general)
        let outcome: CandidateReviewCopyOutcome = sender.copy(markdown) ? .copied : .copyFailed
        switch outcome {
        case .copied:
            copyFeedback = (session.review.selected, true)
        case .copyFailed:
            copyFeedback = (session.review.selected, false)
        case .nothingToCopy:
            copyFeedback = nil
        }
        return outcome
    }
}

private func size(_ item: CandidateScan.Item) -> String {
    item.complete ? format(item.measuredBytes) : (item.measuredBytes > 0 ? "已测 \(format(item.measuredBytes))（部分）" : "未能完整测量")
}

private func format(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}
