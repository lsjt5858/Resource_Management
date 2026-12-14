import Foundation

/// F037 · 目录结果分布分组。
///
/// 只消费 `DiskReport.entries` 中 CLI 已直接观察到的条目：不递归子目录、
/// 不扩大扫描范围、不读取宿主文件日期。目录占用来自 CLI 汇总，不统计条目
/// 内部文件数量；文件类型按文件名可验证扩展名推断。
public struct DiskDistribution: Sendable {
    public enum Measurement: String, Sendable {
        case complete
        case partial
        case unavailable
        case unknown
    }

    /// 修改时间状态。modified_at 是条目修改时间，不等于最近使用时间；
    /// partial / unavailable / unknown 条目一律视为未采集，不猜测。
    public enum MtimeStatus: Sendable {
        /// 可解析且不晚于参考时间的修改时间。
        case measured(Date)
        /// 可解析但晚于参考时间（异常时间戳）。
        case abnormal(Date)
        /// 字段存在但不是可解析的 RFC3339。
        case unparseable(String)
        /// 字段缺失，或条目状态不支持携带修改时间。
        case missing
    }

    public struct ClassifiedEntry: Sendable, Identifiable {
        public var id: String { path }
        public let name: String
        public let path: String
        public let isDirectory: Bool
        public let measurement: Measurement
        /// 完整条目为实测字节；partial 为下界字节；其余为 nil（未知，不当作 0）。
        public let size: Int64?
        /// 文件按文件名推断的扩展名；目录与无扩展名文件为 nil。
        public let inferredExtension: String?
        /// 文件所属互斥族；目录条目为 nil。
        public let family: FileFamily?
        /// CLI 原始 modified_at 字符串；未携带时为 nil。
        public let modifiedAtRaw: String?
        public let mtimeStatus: MtimeStatus
    }

    public struct SizeBucket: Sendable, Identifiable {
        public let id: String
        public let label: String
        public var count: Int
        public var bytes: UInt64
    }

    public struct ExtensionGroup: Sendable, Identifiable {
        public var id: String { extensionHint }
        public let extensionHint: String
        public var count: Int
        /// 仅当组内存在已测得的完整文件时为精确字节；否则为 nil（未能测量，不填 0）。
        public var measuredBytes: UInt64?
    }

    public struct MtimeBucket: Sendable, Identifiable {
        public let id: String
        public let label: String
        public var count: Int
    }

    /// F037 文件族：在扩展名推断之上做互斥归类。仅按文件名后缀推断，不访问
    /// 文件系统；一个文件只落入一个族，目录不计入任何文件族。
    public enum FileFamily: String, Sendable, CaseIterable {
        /// 机器学习 / AI 模型权重。
        case model
        /// 构建产物、编译中间件与打包可执行体。
        case devArtifact
        /// 图片、音频、视频等媒体。
        case media
        /// 归档与备份副本。
        case backup
        /// 磁盘 / 虚拟机映像。
        case image
        /// 其余文件（含无扩展名与未命中后缀）。
        case other

        public var label: String {
            switch self {
            case .model: "模型"
            case .devArtifact: "开发产物"
            case .media: "媒体"
            case .backup: "备份"
            case .image: "映像"
            case .other: "其他"
            }
        }
    }

    public struct FamilyGroup: Sendable, Identifiable {
        public var id: String { family.rawValue }
        public let family: FileFamily
        public var count: Int
        /// 仅当组内存在已测得的完整文件时为精确字节；否则为 nil（未能测量，不填 0）。
        public var measuredBytes: UInt64?
    }

    public private(set) var complete: [ClassifiedEntry]
    public private(set) var partial: [ClassifiedEntry]
    public private(set) var unavailable: [ClassifiedEntry]
    public private(set) var unknown: [ClassifiedEntry]
    public private(set) var sizeBuckets: [SizeBucket]
    public private(set) var extensionGroups: [ExtensionGroup]
    public private(set) var familyGroups: [FamilyGroup]
    public private(set) var mtimeBuckets: [MtimeBucket]

    /// 完整条目实测字节合计；不含 partial 下界，不含未知条目。
    public private(set) var measuredBytes: UInt64
    /// partial 条目的下界字节合计；单列展示，不并入实测合计。
    public private(set) var partialLowerBoundBytes: UInt64

    public var observedCount: Int {
        complete.count + partial.count + unavailable.count + unknown.count
    }

    /// 本次结果是否有任一条目携带 modified_at；全部缺失时分布视图需明示未采集。
    public private(set) var mtimeCollected: Bool

    public init(entries: [DiskReport.Entry], referenceDate: Date = Date()) {
        var complete: [ClassifiedEntry] = []
        var partial: [ClassifiedEntry] = []
        var unavailable: [ClassifiedEntry] = []
        var unknown: [ClassifiedEntry] = []
        var buckets = Self.emptyBuckets()
        var measured: UInt64 = 0
        var lowerBounds: UInt64 = 0
        var extensionOrder: [String] = []
        var extensionCount: [String: Int] = [:]
        var extensionBytes: [String: UInt64] = [:]
        var extensionMeasured: Set<String> = []
        var familyCount: [FileFamily: Int] = [:]
        var familyBytes: [FileFamily: UInt64] = [:]
        var familyMeasured: Set<FileFamily> = []
        var mtimeBuckets = Self.emptyMtimeBuckets()
        var mtimeCollected = false
        var mtimeParser = MtimeParser()

        for entry in entries {
            let (measurement, size) = Self.classify(entry)
            let inferred = entry.is_dir ? nil : Self.inferredExtension(entry.name)
            let family: FileFamily? = entry.is_dir ? nil : Self.family(for: inferred)
            let mtimeStatus = Self.classifyMtime(entry.modified_at, measurement: measurement, reference: referenceDate, parser: &mtimeParser)
            if entry.modified_at != nil { mtimeCollected = true }
            let row = ClassifiedEntry(
                name: entry.name,
                path: entry.path,
                isDirectory: entry.is_dir,
                measurement: measurement,
                size: size,
                inferredExtension: inferred,
                family: family,
                modifiedAtRaw: entry.modified_at,
                mtimeStatus: mtimeStatus
            )
            mtimeBuckets[Self.mtimeBucketIndex(mtimeStatus, reference: referenceDate)].count += 1
            switch measurement {
            case .complete:
                complete.append(row)
                let bytes = UInt64(clamping: size ?? 0)
                measured = Self.saturatingAdd(measured, bytes)
                let index = Self.bucketIndex(for: size ?? 0)
                buckets[index].count += 1
                buckets[index].bytes = Self.saturatingAdd(buckets[index].bytes, bytes)
            case .partial:
                partial.append(row)
                if let bound = size, bound > 0 {
                    lowerBounds = Self.saturatingAdd(lowerBounds, UInt64(clamping: bound))
                }
            case .unavailable:
                unavailable.append(row)
            case .unknown:
                unknown.append(row)
            }

            if !entry.is_dir {
                let key = inferred ?? Self.noExtension
                if extensionCount[key] == nil { extensionOrder.append(key) }
                extensionCount[key, default: 0] += 1
                if measurement == .complete, let bytes = size.map(UInt64.init(clamping:)) {
                    extensionBytes[key] = Self.saturatingAdd(extensionBytes[key] ?? 0, bytes)
                    extensionMeasured.insert(key)
                }
                if let family {
                    familyCount[family, default: 0] += 1
                    if measurement == .complete, let bytes = size.map(UInt64.init(clamping:)) {
                        familyBytes[family] = Self.saturatingAdd(familyBytes[family] ?? 0, bytes)
                        familyMeasured.insert(family)
                    }
                }
            }
        }

        self.complete = complete
        self.partial = partial
        self.unavailable = unavailable
        self.unknown = unknown
        self.sizeBuckets = buckets
        self.mtimeBuckets = mtimeBuckets
        self.measuredBytes = measured
        self.partialLowerBoundBytes = lowerBounds
        self.mtimeCollected = mtimeCollected
        self.extensionGroups = extensionOrder.map { key in
            ExtensionGroup(
                extensionHint: key,
                count: extensionCount[key] ?? 0,
                measuredBytes: extensionMeasured.contains(key) ? extensionBytes[key] ?? 0 : nil
            )
        }
        self.familyGroups = FileFamily.allCases.compactMap { family in
            guard let count = familyCount[family], count > 0 else { return nil }
            return FamilyGroup(
                family: family,
                count: count,
                measuredBytes: familyMeasured.contains(family) ? familyBytes[family] ?? 0 : nil
            )
        }
    }

    // MARK: - Type split

    public var directoryCount: Int { complete.filter(\.isDirectory).count + partial.filter(\.isDirectory).count + unavailable.filter(\.isDirectory).count + unknown.filter(\.isDirectory).count }
    public var fileCount: Int { observedCount - directoryCount }

    /// 目录占用为 CLI 汇总值；这里只累加已测得的完整目录条目，不展开其内部文件。
    public var directoryMeasuredBytes: UInt64 {
        complete.filter(\.isDirectory).reduce(0) { acc, row in
            Self.saturatingAdd(acc, UInt64(clamping: row.size ?? 0))
        }
    }

    public var fileMeasuredBytes: UInt64 {
        complete.filter { !$0.isDirectory }.reduce(0) { acc, row in
            Self.saturatingAdd(acc, UInt64(clamping: row.size ?? 0))
        }
    }

    // MARK: - Classification

    private static func classify(_ entry: DiskReport.Entry) -> (Measurement, Int64?) {
        switch entry.scan_status {
        case "complete":
            // 0 B 是有效实测（空目录/空文件）；负值在 Go 侧表示未知，不转成 0。
            return entry.size >= 0 ? (.complete, entry.size) : (.unknown, nil)
        case "partial":
            // 部分读取语义保留：缺少正向下界时归为 partial 且大小未知，不转入 unknown。
            return entry.size > 0 ? (.partial, entry.size) : (.partial, nil)
        case "unavailable":
            return (.unavailable, nil)
        default:
            return (.unknown, nil)
        }
    }

    // MARK: - Modification time

    private static func classifyMtime(
        _ raw: String?, measurement: Measurement, reference: Date, parser: inout MtimeParser
    ) -> MtimeStatus {
        guard measurement == .complete else { return .missing }
        guard let raw, !raw.isEmpty else { return .missing }
        guard let date = parser.parse(raw) else { return .unparseable(raw) }
        // 容差 60 秒，避免时钟抖动把刚修改的条目判成未来时间。
        if date > reference.addingTimeInterval(60) { return .abnormal(date) }
        return .measured(date)
    }

    // Formatters are reused only within one report; no shared mutable formatter
    // across concurrent reports. Laziness leaves reports without timestamps alone.
    private struct MtimeParser {
        private lazy var internet = Self.formatter(options: [.withInternetDateTime])
        private lazy var fractional = Self.formatter(options: [.withInternetDateTime, .withFractionalSeconds])

        mutating func parse(_ raw: String) -> Date? {
            if let date = internet.date(from: raw) { return date }
            return fractional.date(from: raw)
        }

        private static func formatter(options: ISO8601DateFormatter.Options) -> ISO8601DateFormatter {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = options
            return formatter
        }
    }

    private static func emptyMtimeBuckets() -> [MtimeBucket] {
        [
            MtimeBucket(id: "recent", label: "最近 7 天", count: 0),
            MtimeBucket(id: "month", label: "8 – 30 天", count: 0),
            MtimeBucket(id: "quarter", label: "31 – 90 天", count: 0),
            MtimeBucket(id: "older", label: "更早（>90 天）", count: 0),
            MtimeBucket(id: "abnormal", label: "时间异常", count: 0),
            MtimeBucket(id: "unparseable", label: "无法解析", count: 0),
            MtimeBucket(id: "missing", label: "未提供", count: 0)
        ]
    }

    private static func mtimeBucketIndex(_ status: MtimeStatus, reference: Date) -> Int {
        switch status {
        case .measured(let date):
            let days = reference.timeIntervalSince(date) / 86_400
            if days <= 7 { return 0 }
            if days <= 30 { return 1 }
            if days <= 90 { return 2 }
            return 3
        case .abnormal: return 4
        case .unparseable: return 5
        case .missing: return 6
        }
    }

    public var mtimeMeasuredCount: Int {
        mtimeBuckets.prefix(4).reduce(0) { $0 + $1.count }
    }

    public var mtimeUnparseableCount: Int { mtimeBuckets[5].count }
    public var mtimeMissingCount: Int { mtimeBuckets[6].count }

    private static let noExtension = "无扩展名"

    // MARK: - File family

    /// 后缀到族的映射。判定按 `familyPriority` 顺序命中即停，保证一个文件只入一个族；
    /// 未命中的后缀与无后缀文件归入 `.other`。复合后缀（如 `.tar.gz`）只取末段，
    /// 与扩展名推断口径一致，不额外解析归档内层。
    private static let familySuffixes: [FileFamily: Set<String>] = [
        .image: ["dmg", "iso", "img", "sparseimage", "sparsebundle", "vmdk", "vhd", "vhdx", "vdi", "wim"],
        .backup: ["bak", "backup", "zip", "7z", "rar", "tar", "gz", "tgz", "bz2", "tbz2", "xz", "txz"],
        .model: ["gguf", "safetensors", "onnx", "pt", "pth", "ckpt", "weights", "mlmodel", "tflite", "pb", "h5", "hdf5", "pkl"],
        .devArtifact: ["o", "a", "dylib", "so", "dll", "exe", "wasm", "jar", "class", "pyc", "pyo", "app", "obj", "out"],
        .media: ["png", "jpg", "jpeg", "gif", "webp", "svg", "ico", "icns", "bmp", "tiff", "tif", "mp4", "mov", "mkv", "avi", "webm", "flv", "mp3", "wav", "aac", "flac", "ogg", "m4a", "psd", "ai"]
    ]

    private static let familyPriority: [FileFamily] = [.image, .backup, .model, .devArtifact, .media]

    private static func family(for extension: String?) -> FileFamily {
        guard let ext = `extension` else { return .other }
        for family in familyPriority {
            if familySuffixes[family]?.contains(ext) == true { return family }
        }
        return .other
    }

    /// 仅按文件名后缀推断扩展名；隐藏文件（点开头）、后缀含非字母数字字符
    /// 或无后缀的文件归为“无扩展名”。推断结果不访问文件系统。
    private static func inferredExtension(_ name: String) -> String? {
        guard let dot = name.lastIndex(of: ".") else { return nil }
        guard dot > name.startIndex else { return nil }
        let suffix = name[name.index(after: dot)...]
        guard !suffix.isEmpty, suffix.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        return String(suffix).lowercased()
    }

    // MARK: - Size buckets

    private static func emptyBuckets() -> [SizeBucket] {
        [
            SizeBucket(id: "empty", label: "0 B", count: 0, bytes: 0),
            SizeBucket(id: "b1", label: "1 B – 1 KiB", count: 0, bytes: 0),
            SizeBucket(id: "b1k", label: "1 – 10 KiB", count: 0, bytes: 0),
            SizeBucket(id: "b10k", label: "10 – 100 KiB", count: 0, bytes: 0),
            SizeBucket(id: "b100k", label: "100 KiB – 1 MiB", count: 0, bytes: 0),
            SizeBucket(id: "b1m", label: "1 – 10 MiB", count: 0, bytes: 0),
            SizeBucket(id: "b10m", label: "10 – 100 MiB", count: 0, bytes: 0),
            SizeBucket(id: "b100m", label: "≥ 100 MiB", count: 0, bytes: 0)
        ]
    }

    private static func bucketIndex(for size: Int64) -> Int {
        switch size {
        case 0: return 0
        case 1..<1024: return 1
        case 1024..<10240: return 2
        case 10240..<102400: return 3
        case 102400..<1_048_576: return 4
        case 1_048_576..<10_485_760: return 5
        case 10_485_760..<104_857_600: return 6
        default: return 7
        }
    }

    private static func saturatingAdd(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? .max : sum
    }
}
