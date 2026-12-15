import Foundation
import Testing
@testable import ResourceCore

// F036 · 大文件长期未用判定边界。只按已记录的访问/修改时间分类；缺失、
// 无法解析、未来/异常时间一律未知；不推断可删除性或是否被移动过。

private let reference = Date(timeIntervalSince1970: 1_735_660_800) // 2025-01-01 00:00:00 UTC

private func evaluate(access: String?, modified: String?) -> LargeFileAgeStatus {
    var parser = LargeFileTimestampParser()
    return LargeFileAge.evaluate(
        lastAccessRaw: access,
        modifiedAtRaw: modified,
        reference: reference,
        parser: &parser
    )
}

@Suite struct DiskLargeFileStalenessTests {

    @Test func bothRecordsOlderThan365DaysAreMarkedStale() {
        // 访问 2023-01-01，修改 2023-06-01；较新的一条也早于 2024-01-01  cutoff。
        #expect(evaluate(access: "2023-01-01T00:00:00Z", modified: "2023-06-01T00:00:00Z") == .recordedOlderThan365Days)
    }

    @Test func eitherRecordWithin365DaysIsRecent() {
        #expect(evaluate(access: "2023-01-01T00:00:00Z", modified: "2024-12-30T00:00:00Z") == .recent)
        #expect(evaluate(access: "2024-12-30T00:00:00Z", modified: "2023-06-01T00:00:00Z") == .recent)
    }

    @Test func exactly365DaysOldIsNotStale() {
        // 恰好 365 天前：“超过 365 天”要求严格更早，边界内归为近期。
        let cutoff = reference.addingTimeInterval(-Double(LargeFileAge.staleThresholdDays) * 86_400)
        let iso = ISO8601DateFormatter()
        #expect(evaluate(access: iso.string(from: cutoff), modified: iso.string(from: cutoff)) == .recent)
    }

    @Test func missingEitherRecordIsUnknown() {
        #expect(evaluate(access: nil, modified: "2023-06-01T00:00:00Z") == .unknown)
        #expect(evaluate(access: "2023-01-01T00:00:00Z", modified: nil) == .unknown)
        #expect(evaluate(access: "", modified: "2023-06-01T00:00:00Z") == .unknown)
        #expect(evaluate(access: "2023-01-01T00:00:00Z", modified: "") == .unknown)
    }

    @Test func unparseableRecordIsUnknown() {
        #expect(evaluate(access: "not-a-date", modified: "2023-06-01T00:00:00Z") == .unknown)
        #expect(evaluate(access: "2023-01-01T00:00:00Z", modified: "2023-13-99T00:00:00Z") == .unknown)
        for invalid in ["2023-06-01T00:00:00Zextra", "2023-02-29T00:00:00Z", "2023-04-31T00:00:00Z", "2023-06-01T24:00:00Z"] {
            #expect(evaluate(access: invalid, modified: "2023-01-01T00:00:00Z") == .unknown)
        }
        #expect(evaluate(access: "2024-02-29T12:00:00+08:00", modified: "2023-01-01T00:00:00Z") == .recent)
    }

    @Test func futureOrAbnormalRecordIsUnknown() {
        let next = ISO8601DateFormatter().string(from: reference.addingTimeInterval(1))
        #expect(evaluate(access: next, modified: "2023-06-01T00:00:00Z") == .unknown)
        #expect(evaluate(access: "2026-12-15T00:00:00Z", modified: "2023-06-01T00:00:00Z") == .unknown)
        #expect(evaluate(access: "2023-01-01T00:00:00Z", modified: "2026-12-15T00:00:00Z") == .unknown)
    }

    @Test func fractionalSecondsTimestampParses() {
        #expect(evaluate(access: "2023-01-01T00:00:00.123Z", modified: "2023-06-01T00:00:00.456Z") == .recordedOlderThan365Days)
    }
}
