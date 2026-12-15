import Foundation

// F036 · 大文件“长期未用”判定。只读证据分类，不推断文件可以删除，也不推断
// 文件从未被移动过；访问/修改时间来自本次扫描记录，缺失或不可信时一律未知。

/// 大文件访问/修改记录的年龄状态。
public enum LargeFileAgeStatus: Equatable, Sendable {
    /// 两条记录都可解析、不晚于参考时间，且较新的一条距今超过 365 天。
    case recordedOlderThan365Days
    /// 两条记录都有效，但未超过 365 天。
    case recent
    /// 任一记录缺失、空串、无法解析、未来时间或异常时间；证据不足，不猜测。
    case unknown
}

public enum LargeFileAge {
    /// “长期未用”阈值：365 天。
    public static let staleThresholdDays = 365
    static let daySeconds: TimeInterval = 86_400

    /// 按两条记录中较新的一条判定：只有两者都可信、且较新者也早于
    /// `reference - 365 天` 才记为长期未用；任一不可信即未知。
    public static func evaluate(
        lastAccessRaw: String?,
        modifiedAtRaw: String?,
        reference: Date,
        parser: inout LargeFileTimestampParser
    ) -> LargeFileAgeStatus {
        guard let access = parser.parse(lastAccessRaw),
              let modified = parser.parse(modifiedAtRaw) else {
            return .unknown
        }
        if access > reference || modified > reference {
            return .unknown
        }
        let newest = max(access, modified)
        let cutoff = reference.addingTimeInterval(-Double(staleThresholdDays) * daySeconds)
        return newest < cutoff ? .recordedOlderThan365Days : .recent
    }
}

/// RFC3339（含/不含小数秒）时间解析器。Formatter 只在单次判定内复用，不跨报告共享。
public struct LargeFileTimestampParser {
    private lazy var internet = Self.formatter(options: [.withInternetDateTime])
    private lazy var fractional = Self.formatter(options: [.withInternetDateTime, .withFractionalSeconds])
    // Foundation accepts trailing text and normalizes impossible dates. Neither
    // is suitable evidence that a file was unused. Match the full Go wire format.
    private static let wireFormat = #"\A[0-9]{4}-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12][0-9]|3[01])T(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](?:\.[0-9]{1,9})?(?:Z|[+-](?:[01][0-9]|2[0-3]):[0-5][0-9])\z"#

    public init() {}

    public mutating func parse(_ raw: String?) -> Date? {
        guard let raw, (20...35).contains(raw.utf8.count),
              raw.range(of: Self.wireFormat, options: .regularExpression) != nil else { return nil }
        let fields = raw.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard fields.count == 3, fields[0] > 0 else { return nil }
        let year = fields[0], month = fields[1], day = fields[2]
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let monthLengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard day <= monthLengths[month - 1] else { return nil }
        return raw.contains(".") ? fractional.date(from: raw) : internet.date(from: raw)
    }

    private static func formatter(options: ISO8601DateFormatter.Options) -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = options
        return formatter
    }
}
