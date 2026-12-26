import ResourceCore
import SwiftUI

/// Legacy status history cannot distinguish a confirmed zero from a reset or failed sample.
/// Keep holes at their original sampling index, and never connect across them.
struct NetworkTrendSeries {
    let download: [Double?]
    let upload: [Double?]
    let upperBound: Double?

    init(_ history: NetworkDetail.History?) {
        self.init(samples: zip(history?.rx ?? [], history?.tx ?? []).map { Sample(download: $0.0, upload: $0.1) })
    }

    struct Sample: Equatable {
        let download: Double?
        let upload: Double?

        static func from(_ detail: NetworkDetail?) -> Self {
            let history = detail?.interfaces?.isEmpty == false ? detail?.history : nil
            return Self(download: history?.rx.last, upload: history?.tx.last)
        }
    }

    static let limit = 120

    init(samples: [Sample]) {
        let bounded = samples.suffix(Self.limit)
        download = bounded.map { Self.positive($0.download) }
        upload = bounded.map { Self.positive($0.upload) }
        upperBound = (download + upload).compactMap { $0 }.max()
    }

    private static func positive(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }

    static func segments(_ points: [Double?]) -> [[Int]] {
        var result: [[Int]] = []
        var current: [Int] = []
        for index in points.indices {
            if points[index] != nil { current.append(index) }
            else if !current.isEmpty { result.append(current); current.removeAll() }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}

struct NetworkSnapshotDetails: View {
    let detail: NetworkDetail?
    var samples: [NetworkTrendSeries.Sample] = []
    @Environment(\.locale) private var locale

    var body: some View {
        let trend = samples.count > 1 ? NetworkTrendSeries(samples: samples) : NetworkTrendSeries(detail?.history)
        VStack(alignment: .leading, spacing: 10) {
            Text("快照流量趋势").font(.headline)
            if let maximum = trend.upperBound {
                Canvas { context, size in
                    draw(trend.download, tint: .blue, context: context, size: size, maximum: maximum)
                    draw(trend.upload, tint: .green, context: context, size: size, maximum: maximum, dashed: true)
                }
                .frame(height: 92).padding(8)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
                Text("按采样顺序 · 下载实线／上传虚线 · 共同上限 \(rate(maximum))")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text(historyNote).font(.callout).foregroundStyle(.secondary)
            }
            DisclosureGroup("接口与采样详情") {
                VStack(alignment: .leading, spacing: 6) {
                    if samples.count > 1 { Text("来自本窗口已读取的快照，不是连续监控。") }
                    if trend.upperBound != nil {
                        Text("快照含 \(trend.download.count) 个采样位置，下载有效 \(trend.download.compactMap { $0 }.count) 个，上传有效 \(trend.upload.compactMap { $0 }.count) 个。无法确认的读数留空。")
                    }
                    interfaces
                }.font(.caption).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
            }.font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var interfaces: some View {
        switch detail?.interfaceListState {
            case .retained:
                ForEach(Array((detail?.interfaces ?? []).enumerated()), id: \.offset) { _, row in
                    HStack {
                        Text(row.name).lineLimit(1)
                        Spacer()
                        Text("下载 \(rate(row.rxRateMBs)) · 上传 \(rate(row.txRateMBs))").monospacedDigit()
                    }.font(.caption)
                }
                if let count = detail?.droppedInterfaceCount, count > 0 {
                    Text("有 \(count) 条接口记录无法解析。").font(.caption).foregroundStyle(.secondary)
                }
            case .empty: Text("快照未列出接口，不代表没有网络连接。").font(.caption)
            case .allDropped: Text("接口记录均无法解析。").font(.caption)
            default: Text("没有可用的接口快照。").font(.caption)
        }
    }

    private var historyNote: String {
        switch detail?.historyState {
        case .malformedPoint, .missingSide, .unpaired: "历史不完整，不能对齐上传和下载。"
        case .paired: "没有可确认的正速率读数；不把零值占位当作网络空闲。"
        default: "这份快照没有速率历史。"
        }
    }

    private func rate(_ value: Double?) -> String { NetworkAggregateRates.rateText(value, locale: locale) }

    private func draw(_ values: [Double?], tint: Color, context: GraphicsContext, size: CGSize,
                      maximum: Double, dashed: Bool = false) {
        for indices in NetworkTrendSeries.segments(values) {
            let points = indices.compactMap { index -> CGPoint? in
                guard let value = values[index] else { return nil }
                let inset: CGFloat = 4
                let width = max(0, size.width - inset * 2)
                let height = max(0, size.height - inset * 2)
                let x = values.count == 1 ? size.width / 2 : inset + width * CGFloat(index) / CGFloat(values.count - 1)
                return CGPoint(x: x, y: inset + height * (1 - CGFloat(value / maximum)))
            }
            guard let first = points.first else { continue }
            if points.count == 1 {
                let mark = CGRect(x: first.x - 2, y: first.y - 2, width: 4, height: 4)
                if dashed { context.stroke(Path(mark), with: .color(tint), lineWidth: 1) }
                else { context.fill(Path(ellipseIn: mark), with: .color(tint)) }
            } else {
                let path = Path { path in
                    path.move(to: first)
                    path.addLines(points)
                }
                context.stroke(path, with: .color(tint), style: StrokeStyle(lineWidth: 1.8, dash: dashed ? [4, 3] : []))
            }
        }
    }
}
