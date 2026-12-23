import ResourceCore
import SwiftUI

/// 状态卡片趋势图的只读样本累积器。每次成功读取快照才追加一个真实读数；
/// 缺失或非法字段不补零；达到上限后丢弃最旧样本。预览样例使用独立的确定性
/// 合成曲线，仅用于离屏预览，不混入真实运行历史。
struct StatusTrendStore: Equatable {
    static let limit = 36

    private(set) var gpu: [Double] = []
    private(set) var memory: [Double] = []
    private(set) var battery: [Double] = []
    private(set) var rx: [Double] = []
    private(set) var tx: [Double] = []

    mutating func record(_ snapshot: Snapshot?) {
        guard let snapshot else { return }
        append(snapshot.gpu?.first?.usagePercent, to: \.gpu, bounds: 0...100)
        append(snapshot.memory?.used_percent, to: \.memory, bounds: 0...100)
        append(snapshot.batteryEvidence.batteries?.first?.percent, to: \.battery, bounds: 0...100)
        let detail = snapshot.networkDetail
        if detail.interfaces?.isEmpty == false, let history = detail.history,
           let receive = history.rx.last, let send = history.tx.last {
            append(receive, to: \.rx, bounds: nil)
            append(send, to: \.tx, bounds: nil)
        }
    }

    private mutating func append(_ value: Double?, to keyPath: WritableKeyPath<StatusTrendStore, [Double]>,
                                 bounds: ClosedRange<Double>?) {
        guard let value, value.isFinite else { return }
        if let bounds, !bounds.contains(value) { return }
        var series = self[keyPath: keyPath]
        series.append(value)
        if series.count > Self.limit { series.removeFirst(series.count - Self.limit) }
        self[keyPath: keyPath] = series
    }

    /// Deterministic preview-only curves around the fixture's current values.
    static func preview(_ snapshot: Snapshot?) -> StatusTrendStore {
        var store = StatusTrendStore()
        func curve(base: Double?, amplitude: Double, phase: Double) -> [Double] {
            guard let base, base.isFinite else { return [] }
            return (0..<24).map { index in
                let t = Double(index) / 23
                let value = base + sin(t * .pi * 2 + phase) * amplitude + sin(t * .pi * 5 + phase) * amplitude * 0.35
                return min(100, max(0, value))
            }
        }
        store.gpu = curve(base: snapshot?.gpu?.first?.usagePercent, amplitude: 4, phase: 1.1)
        store.memory = curve(base: snapshot?.memory?.used_percent, amplitude: 3, phase: 0.8)
        store.battery = curve(base: snapshot?.batteryEvidence.batteries?.first?.percent, amplitude: 2, phase: 1.5)
        let detail = snapshot?.networkDetail
        if detail?.interfaces?.isEmpty == false, let history = detail?.history, history.rx.count >= 2 {
            store.rx = history.rx
            store.tx = history.tx
            if store.rx.count > limit { store.rx.removeFirst(store.rx.count - limit) }
            if store.tx.count > limit { store.tx.removeFirst(store.tx.count - limit) }
        } else {
            store.rx = curve(base: 1.2, amplitude: 0.8, phase: 0.3)
            store.tx = curve(base: 0.3, amplitude: 0.18, phase: 0.9)
        }
        return store
    }
}

/// 卡片内嵌曲线图的归一化判据，便于单独回归。
enum CardTrendGeometry {
    static func normalized(_ values: [Double], range: ClosedRange<Double>? = nil) -> [Double] {
        let clean = values.filter(\.isFinite)
        guard !clean.isEmpty else { return [] }
        if let range, range.upperBound > range.lowerBound {
            return clean.map { min(1, max(0, ($0 - range.lowerBound) / (range.upperBound - range.lowerBound))) }
        }
        guard let low = clean.min(), let high = clean.max(), high > low else {
            return clean.map { _ in 0.5 }
        }
        return clean.map { ($0 - low) / (high - low) }
    }

    static func sharedMaximum(_ series: [[Double]]) -> Double {
        let finite = series.flatMap { $0 }.filter { $0.isFinite && $0 >= 0 }
        return finite.max() ?? 0
    }
}

/// 状态卡片里的紧凑趋势图：实线 + 渐变面积。没有可比较的样本时不占空间。
struct CardTrendChart: View {
    let values: [Double]
    var secondary: [Double] = []
    let tint: Color
    var secondaryTint: Color? = nil
    var range: ClosedRange<Double>? = nil
    var height: CGFloat = 24

    var body: some View {
        let points = CardTrendGeometry.normalized(values, range: range)
        let secondaryPoints = CardTrendGeometry.normalized(secondary, range: range)
        if values.filter(\.isFinite).count >= 2 {
            Canvas { context, size in
                drawArea(points, tint: tint, context: context, size: size)
                if secondaryPoints.count >= 2, let secondaryTint {
                    drawLine(secondaryPoints, tint: secondaryTint.opacity(0.75), context: context, size: size)
                }
            }
            .frame(height: height)
            .accessibilityHidden(true)
        }
    }

    private func positions(_ points: [Double], size: CGSize) -> [CGPoint] {
        let inset: CGFloat = 2
        let width = max(0, size.width - inset * 2)
        let height = max(0, size.height - inset * 2)
        return points.enumerated().map { index, value in
            let x = points.count == 1 ? size.width / 2 : inset + width * CGFloat(index) / CGFloat(points.count - 1)
            return CGPoint(x: x, y: inset + height * (1 - CGFloat(value)))
        }
    }

    private func drawArea(_ points: [Double], tint: Color, context: GraphicsContext, size: CGSize) {
        guard points.count >= 2 else { return }
        let line = positions(points, size: size)
        var path = Path()
        path.move(to: CGPoint(x: line[0].x, y: size.height))
        for point in line { path.addLine(to: point) }
        path.addLine(to: CGPoint(x: line[line.count - 1].x, y: size.height))
        path.closeSubpath()
        context.fill(path, with: .linearGradient(
            Gradient(colors: [tint.opacity(0.28), tint.opacity(0.02)]),
            startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: size.height)))
        drawLine(points, tint: tint, context: context, size: size)
    }

    private func drawLine(_ points: [Double], tint: Color, context: GraphicsContext, size: CGSize) {
        let line = positions(points, size: size)
        guard let first = line.first else { return }
        var path = Path()
        path.move(to: first)
        for point in line.dropFirst() { path.addLine(to: point) }
        context.stroke(path, with: .color(tint), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
    }
}
