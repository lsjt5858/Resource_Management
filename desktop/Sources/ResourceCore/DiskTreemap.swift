import Foundation

/// F035 · 目录直接条目的占用面积图（treemap）纯模型。
///
/// 只消费本次 CLI 直接返回的条目，不递归子目录、不额外 stat、不读取宿主
/// 索引。只有 `complete` 且实测占用 `> 0` 的条目参与面积；0 B 实测、部分读取
/// （只拿到下界）、不可用、状态未知各自独立计数，不拼进面积，也不暗示覆盖
/// 整盘。布局在归一化单位矩形内确定性生成：同一份输入两次得到相同瓦片矩形。
public struct DiskTreemap: Sendable {
    /// 归一化矩形，坐标与边长都在 `0...1`，原点为左上角。
    public struct Rect: Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double
    }

    public struct Tile: Identifiable, Sendable {
        public var id: String { path }
        public let name: String
        public let path: String
        public let isDirectory: Bool
        /// 可核验的实测字节；聚合余量瓦片为被合并条目的字节合计。
        public let bytes: UInt64
        /// 该瓦片合计是否已在 UInt64 上饱和；为 true 时 `bytes` 不是精确值，
        /// 界面不得按精确容量展示。
        public let bytesSaturated: Bool
        /// 占实测合计的比例，`0...1`。
        public let fraction: Double
        public let rect: Rect
        /// 超出瓦片上限后聚合的“其余”余量瓦片。
        public let isAggregate: Bool
    }

    /// 被并入聚合余量瓦片的成员明细（纯模型，不参与布局）。排序与 `measured`
    /// 一致：字节降序、同字节路径升序；供批准后的就地展开复用，当前不渲染。
    public struct HiddenMember: Equatable, Sendable, Identifiable {
        public var id: String { path }
        public let name: String
        public let path: String
        public let isDirectory: Bool
        public let bytes: UInt64
    }

    /// 未参与面积的分组计数与下界合计。
    public struct Excluded: Equatable, Sendable {
        public var zeroMeasured: Int = 0
        public var partial: Int = 0
        public var unavailable: Int = 0
        public var unknown: Int = 0
        /// partial 条目的下界字节合计；没有正向下界时保持 0，不计入实测。
        public var partialLowerBoundBytes: UInt64 = 0
    }

    public private(set) var tiles: [Tile]
    public private(set) var measuredBytes: UInt64
    /// 实测合计是否已在 UInt64 上饱和；为 true 时 `measuredBytes` 不是精确
    /// 字节，界面不得按精确容量展示。
    public private(set) var measuredBytesSaturated: Bool
    public private(set) var excluded: Excluded
    /// 被并入聚合余量瓦片的条目数。
    public private(set) var hiddenCount: Int
    /// 被并入聚合余量瓦片的字节合计（饱和值，仅作展示上限）。
    public private(set) var hiddenBytes: UInt64
    /// 被并入聚合余量瓦片的成员明细；顺序与聚合前的实测排序一致。
    public private(set) var hiddenMembers: [HiddenMember]
    public let tileLimit: Int

    /// - Parameters:
    ///   - entries: 本次结果的直接条目。
    ///   - tileLimit: 单图最多展开的实测条目数；超出部分聚合成一个余量瓦片，
    ///     面积仍按字节比例保留，不丢弃。
    public init(entries: [DiskReport.Entry], tileLimit: Int = 30) {
        var measured: [Measured] = []
        var excluded = Excluded()
        var measuredTotal: UInt64 = 0
        var measuredWeight: Double = 0
        var measuredOverflowed = false

        for entry in entries {
            switch entry.scan_status {
            case "complete":
                guard entry.size >= 0 else {
                    excluded.unknown += 1
                    continue
                }
                let bytes = UInt64(clamping: entry.size)
                if bytes == 0 {
                    excluded.zeroMeasured += 1
                    continue
                }
                measured.append(Measured(name: entry.name, path: entry.path,
                                         isDirectory: entry.is_dir, bytes: bytes))
                let (sum, overflow) = DiskTreemap.saturatingAdd(measuredTotal, bytes)
                measuredTotal = sum
                measuredOverflowed = measuredOverflowed || overflow
                measuredWeight += Double(bytes)
            case "partial":
                excluded.partial += 1
                if entry.size > 0 {
                    excluded.partialLowerBoundBytes = DiskTreemap.saturatingAdd(
                        excluded.partialLowerBoundBytes, UInt64(clamping: entry.size)).0
                }
            case "unavailable":
                excluded.unavailable += 1
            default:
                excluded.unknown += 1
            }
        }

        // 确定性排序：字节降序，同字节按路径升序，避免并列时顺序抖动。
        measured.sort {
            $0.bytes == $1.bytes ? $0.path < $1.path : $0.bytes > $1.bytes
        }

        let limit = max(1, tileLimit)
        let visible = Array(measured.prefix(limit))
        let hidden = Array(measured.dropFirst(limit))
        let hiddenMembers = hidden.map {
            HiddenMember(name: $0.name, path: $0.path,
                         isDirectory: $0.isDirectory, bytes: $0.bytes)
        }
        var hiddenBytes: UInt64 = 0
        var hiddenWeight: Double = 0
        var hiddenOverflowed = false
        for item in hidden {
            let (sum, overflow) = DiskTreemap.saturatingAdd(hiddenBytes, item.bytes)
            hiddenBytes = sum
            hiddenOverflowed = hiddenOverflowed || overflow
            hiddenWeight += Double(item.bytes)
        }

        var seeds: [Seed] = visible.map { m in
            Seed(name: m.name, path: m.path, isDirectory: m.isDirectory, bytes: m.bytes,
                 weight: Double(m.bytes), bytesSaturated: false, isAggregate: false)
        }
        if !hidden.isEmpty {
            seeds.append(Seed(name: "其余 \(hidden.count) 项",
                              path: "__treemap_aggregate_\(hidden.count)",
                              isDirectory: false, bytes: hiddenBytes,
                              weight: hiddenWeight, bytesSaturated: hiddenOverflowed,
                              isAggregate: true))
        }

        // 比例用未饱和 Double 权重；合计即使溢出 UInt64，比例也不会总和 >1。
        let fractions = seeds.map { seed -> Double in
            guard measuredWeight > 0, seed.weight > 0 else { return 0 }
            return seed.weight / measuredWeight
        }

        let placed = DiskTreemap.squarify(seeds: seeds, fractions: fractions,
                                          in: Rect(x: 0, y: 0, width: 1, height: 1))

        self.tiles = placed
        self.measuredBytes = measuredTotal
        self.measuredBytesSaturated = measuredOverflowed
        self.excluded = excluded
        self.hiddenCount = hidden.count
        self.hiddenBytes = hiddenBytes
        self.hiddenMembers = hiddenMembers
        self.tileLimit = limit
    }

    public var hasMeasuredArea: Bool { !tiles.isEmpty }

    // MARK: - 布局

    private struct Measured {
        let name: String
        let path: String
        let isDirectory: Bool
        let bytes: UInt64
    }

    private struct Seed {
        let name: String
        let path: String
        let isDirectory: Bool
        let bytes: UInt64
        /// 未饱和 Double 权重，仅用于面积比例。
        let weight: Double
        let bytesSaturated: Bool
        let isAggregate: Bool
    }

    private static func squarify(seeds: [Seed], fractions: [Double],
                                 in rect: Rect) -> [Tile] {
        guard !seeds.isEmpty else { return [] }
        let items = zip(seeds, fractions).map { seed, fraction in
            LayoutItem(seed: seed, area: max(0, fraction))
        }

        var remaining = rect
        var remainingSum = items.reduce(0.0) { $0 + $1.area }
        var rows: [[LayoutItem]] = []
        var current: [LayoutItem] = []
        var currentSum = 0.0

        for item in items {
            if current.isEmpty {
                current = [item]
                currentSum = item.area
                continue
            }
            let candidateSum = currentSum + item.area
            if worst(current, sum: currentSum, rect: remaining)
                >= worst(current + [item], sum: candidateSum, rect: remaining) {
                current.append(item)
                currentSum = candidateSum
            } else {
                rows.append(current)
                current = [item]
                currentSum = item.area
            }
        }
        rows.append(current)

        var tiles: [Tile] = []
        for row in rows {
            let sum = row.reduce(0.0) { $0 + $1.area }
            let (placed, nextRemaining, nextSum) = place(row, sum: sum, remainingSum: remainingSum, in: remaining)
            tiles.append(contentsOf: placed)
            remaining = nextRemaining
            remainingSum = nextSum
        }
        return tiles
    }

    private struct LayoutItem {
        let seed: Seed
        let area: Double
    }

    /// 一行在当前剩余矩形的短边方向铺条；返回该行瓦片、收窄后的剩余矩形与
    /// 剩余份额。条带沿主轴的尺寸按“行份额 / 剩余份额”折算，避免对剩余矩形
    /// 二次折扣。
    private static func place(_ row: [LayoutItem], sum: Double, remainingSum: Double,
                              in rect: Rect) -> ([Tile], Rect, Double) {
        guard !row.isEmpty, sum > 0, remainingSum > 0 else { return ([], rect, remainingSum) }
        var tiles: [Tile] = []
        let share = sum / remainingSum
        let nextSum = max(0, remainingSum - sum)

        if rect.width >= rect.height {
            let stripWidth = rect.width * share
            var y = rect.y
            for item in row {
                let height = rect.height * (item.area / sum)
                let box = Rect(x: rect.x, y: y, width: stripWidth, height: height)
                tiles.append(makeTile(item, fraction: item.area, rect: box))
                y += height
            }
            let next = Rect(x: rect.x + stripWidth, y: rect.y,
                            width: max(0, rect.width - stripWidth), height: rect.height)
            return (tiles, next, nextSum)
        } else {
            let stripHeight = rect.height * share
            var x = rect.x
            for item in row {
                let width = rect.width * (item.area / sum)
                let box = Rect(x: x, y: rect.y, width: width, height: stripHeight)
                tiles.append(makeTile(item, fraction: item.area, rect: box))
                x += width
            }
            let next = Rect(x: rect.x, y: rect.y + stripHeight,
                            width: rect.width, height: max(0, rect.height - stripHeight))
            return (tiles, next, nextSum)
        }
    }

    private static func makeTile(_ item: LayoutItem, fraction: Double, rect: Rect) -> Tile {
        Tile(name: item.seed.name, path: item.seed.path,
             isDirectory: item.seed.isDirectory, bytes: item.seed.bytes,
             bytesSaturated: item.seed.bytesSaturated,
             fraction: fraction, rect: rect, isAggregate: item.seed.isAggregate)
    }

    /// Squarify 长宽比代价：行内最大面积与条带边长的比值，越小越接近正方形。
    private static func worst(_ row: [LayoutItem], sum: Double, rect: Rect) -> Double {
        guard sum > 0 else { return .infinity }
        let shortSide = min(rect.width, rect.height)
        guard shortSide > 0 else { return .infinity }
        let maxArea = row.map(\.area).max() ?? 0
        guard maxArea > 0 else { return .infinity }
        let sideSquared = shortSide * shortSide
        return max(maxArea * sideSquared / sum, sum / (sideSquared * maxArea))
    }

    /// 返回饱和合计与是否发生溢出。
    private static func saturatingAdd(_ lhs: UInt64, _ rhs: UInt64) -> (UInt64, Bool) {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return (overflow ? .max : sum, overflow)
    }
}
