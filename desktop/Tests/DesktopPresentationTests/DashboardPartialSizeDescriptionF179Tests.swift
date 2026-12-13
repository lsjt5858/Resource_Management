import SwiftUI
#if !F179_STANDALONE
import Testing
@testable import ResourceCore
@testable import ResourceManagement
#endif

// F179 · 部分读取文案口径。离屏纯函数断言：不启动应用、不读宿主目录。
// - complete 实测真零与正字节保留既有格式；
// - partial 带正向下界保留“至少 …（部分）”；
// - partial 没有可靠正下界（0 / 负值）返回精确文案「扫描不完整，大小未核实」；
// - unavailable / 未知状态仍为「未能测量」，不折叠成同一文案。

private enum F179CheckError: Error { case mismatch(String) }

private func expect(_ condition: Bool, _ label: String) throws {
    guard condition else { throw F179CheckError.mismatch(label) }
}

private func formatterBytes(_ value: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
}

func checkF179PartialSizeDescription() throws {
    // 完整实测：真零与正字节都走既有格式，不被归为未核实。
    let completeZero = DashboardFormat.scanDescription("complete", 0)
    try expect(completeZero == formatterBytes(0), "complete 0 B retained: \(completeZero)")
    let completeBytes = DashboardFormat.scanDescription("complete", 2048)
    try expect(completeBytes == formatterBytes(2048), "complete positive retained: \(completeBytes)")
    try expect(completeZero != "扫描不完整，大小未核实", "complete zero is not partial-unverified")

    // partial 正下界保留既有“至少 …（部分）”形态。
    let partialBound = DashboardFormat.scanDescription("partial", 1024)
    try expect(partialBound.hasPrefix("至少"), "partial positive keeps lower-bound prefix: \(partialBound)")
    try expect(partialBound.hasSuffix("（部分）"), "partial positive keeps partial suffix: \(partialBound)")
    try expect(partialBound.contains(formatterBytes(1024)), "partial positive keeps bytes: \(partialBound)")

    // partial 无可信正下界（0 或负值）返回精确文案。
    for bad in [Int64(0), -1, -100] {
        let text = DashboardFormat.scanDescription("partial", bad)
        try expect(text == "扫描不完整，大小未核实", "partial \(bad) exact phrase: \(text)")
    }

    // 不可用与未知状态维持既有「未能测量」，不与 partial 未核实文案混用。
    try expect(DashboardFormat.scanDescription("unavailable", 0) == "未能测量", "unavailable stays unmeasured")
    try expect(DashboardFormat.scanDescription("weird-status", 0) == "未能测量", "unknown stays unmeasured")

    // 聚合卡口径：无 partial 条目为不适用；有 partial 但无正下界共用精确文案；
    // 有正下界保留「至少 …」。
    try expect(DashboardFormat.partialAggregateDescription(partialCount: 0, lowerBoundBytes: 0) == "不适用", "no partial entry is not-applicable")
    try expect(DashboardFormat.partialAggregateDescription(partialCount: 3, lowerBoundBytes: 0) == "扫描不完整，大小未核实", "partial cohort without bound uses exact phrase")
    let aggregateBound = DashboardFormat.partialAggregateDescription(partialCount: 3, lowerBoundBytes: 11_192)
    try expect(aggregateBound.hasPrefix("至少"), "partial cohort with bound keeps lower bound: \(aggregateBound)")

    // 上界超出 Int64.max 保留既有「超出显示范围」告警，不被钳制成普通字节串。
    let overflow = DashboardFormat.partialAggregateDescription(partialCount: 1, lowerBoundBytes: UInt64(Int64.max) + 1)
    try expect(overflow == "超出显示范围", "upper bound beyond Int64.max keeps alert: \(overflow)")
}

#if !MOLE_MEMORY_CHECK && !F179_STANDALONE
@Suite struct DashboardPartialSizeDescriptionF179Tests {
    @Test func partialLowerBoundPhrasing() throws {
        try checkF179PartialSizeDescription()
    }
}
#endif

#if F179_STANDALONE
@main struct F179StandaloneRunner {
    static func main() throws {
        try checkF179PartialSizeDescription()
        print("PASS F179: partial size description runner assertions executed")
    }
}
#endif
