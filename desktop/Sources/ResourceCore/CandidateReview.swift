import Foundation

/// Selection is local to one scan snapshot and never authorizes a file operation.
public struct CandidateReview: Sendable {
    public enum Risk: String, Sendable {
        case recommended = "建议优先审查"
        case manual = "需人工确认"
        case protected = "保留 · 不可勾选"
    }

    public enum Scope: Sendable {
        case recommended, all, category(CandidateScan.Category), none
    }

    public let report: CandidateScan.Report
    public private(set) var selected: Set<String> = []
    private var exclusions: CandidateExclusions

    public init(report: CandidateScan.Report, exclusions: CandidateExclusions = CandidateExclusions()) {
        self.report = report
        self.exclusions = exclusions
    }

    public var visibleItems: [CandidateScan.Item] {
        report.items.filter { !exclusions.excludesCandidate($0.url, category: $0.category) }
    }

    public mutating func updateExclusions(_ exclusions: CandidateExclusions) {
        self.exclusions = exclusions
        let eligible = visibleItems.filter { risk(for: $0) != .protected }.map(\.id)
        selected.formIntersection(eligible)
    }

    public func risk(for item: CandidateScan.Item) -> Risk {
        if !item.complete || item.evidence.requiresRetention { return .protected }
        if item.category == .testCache && report.complete { return .recommended }
        return .manual
    }

    public func retentionNote(for item: CandidateScan.Item) -> String {
        switch risk(for: item) {
        case .protected:
            if !item.complete { return "范围或占用未能完整核实；本次只展示，不加入待审查清单。" }
            return item.evidence.retentionReasons.joined(separator: "；") + "。可在条件变化后刷新；本次不加入待审查清单。"
        case .recommended: return "已识别为测试或检查缓存，可以优先核对识别依据和本次证据。"
        case .manual:
            if !report.complete { return "本次报告不完整，不能自动推荐；可手动加入审查清单，不代表可以删除。" }
            return item.category == .dependencies ? "依赖可能仍在使用，重新安装可能需要网络或私有源。" : "构建目录可能仍在使用，重建依赖项目当前配置。"
        }
    }

    public mutating func set(_ id: String, selected enabled: Bool) {
        guard let item = visibleItems.first(where: { $0.id == id }), risk(for: item) != .protected else { return }
        if enabled { selected.insert(id) } else { selected.remove(id) }
    }

    public mutating func apply(_ scope: Scope) {
        switch scope {
        case .none: selected.removeAll()
        case .recommended: selected = Set(visibleItems.filter { risk(for: $0) == .recommended }.map(\.id))
        case .all: selected = Set(visibleItems.filter { risk(for: $0) != .protected }.map(\.id))
        case .category(let category):
            selected.formUnion(visibleItems.filter { $0.category == category && risk(for: $0) != .protected }.map(\.id))
        }
    }

    // Recheck protection per item, matching the Markdown export: a protected
    // duplicate of a reviewable path must not appear in the summary or its
    // size total even though selection is keyed by path id.
    public var selectedItems: [CandidateScan.Item] {
        visibleItems.filter { selected.contains($0.id) && risk(for: $0) != .protected }
    }
    public var selectedEstimatedBytes: Int64? {
        var total: Int64 = 0
        for item in selectedItems {
            let (sum, overflow) = total.addingReportingOverflow(item.measuredBytes)
            if overflow { return nil }
            total = sum
        }
        return total
    }
}
