import Foundation

// F055 · 网络详情（离线只读首版）核心模型。
//
// 证据范围：只复用状态快照里已经采集好的接口行与速率历史，字段口径对齐 Go
// `cmd/status` 的 `network` / `network_history` JSON：
//   - 接口行：`name`、`rx_rate_mbs`、`tx_rate_mbs`；
//   - 历史：`rx_history`、`tx_history`。
//
// 首版边界（本层不做的事）：
//   - 不发起任何网络请求、不做测速、不做延迟探测；
//   - 不读取代理配置：快照里的 `proxy` 段整体忽略，模型不提供代理表示；
//   - 不记录实际 IP、MAC、SSID：接口行的 `ip` 字段刻意不解码、不存储，模型
//     也没有 MAC / SSID 属性；
//   - 不推断默认路由或活动接口：Go 的路由标志不进 JSON，这里不按名称、顺序
//     或速率高低反推；
//   - 速率是 Go 两次计数器差值得到的瞬时 MB/s。`0.0` 由采集端原样保留，本层
//     不把零判作空闲：冷启动 priming、计数器缺失或采集失败都可能出现双零。
//   - 历史序列按采集时刻成对校验：RX/TX 等长、逐项有效且至少一个有效点才保留，
//     否则整段置 nil，不跨侧剔除元素造成时刻错配。

public struct NetworkDetail: Decodable, Sendable, Equatable {
    public struct Interface: Sendable, Equatable {
        /// 接口名（如 `en0`）；来自快照，不据此推断默认路由或活动接口。
        public let name: String
        /// 接收速率（MB/s）。`nil` 表示该字段不可用（类型异常、非有限值或负值）；
        /// `0.0` 是采集端给出的读数，不代表空闲。
        public let rxRateMBs: Double?
        /// 发送速率（MB/s），口径同 `rxRateMBs`。
        public let txRateMBs: Double?

        fileprivate init?(from decoder: any Decoder) {
            let fields = try? decoder.container(keyedBy: Keys.self)
            guard let nameRaw = try? fields?.decode(String.self, forKey: .name) else { return nil }
            let name = nameRaw.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty,
                  name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else { return nil }
            self.name = name
            rxRateMBs = Self.rate(try? fields?.decode(Double.self, forKey: .rx))
            txRateMBs = Self.rate(try? fields?.decode(Double.self, forKey: .tx))
        }

        private static func rate(_ value: Double?) -> Double? {
            guard let value, value.isFinite, value >= 0 else { return nil }
            return value
        }

        private enum Keys: String, CodingKey {
            case name
            case rx = "rx_rate_mbs"
            case tx = "tx_rate_mbs"
        }
    }

    public struct History: Sendable, Equatable {
        public let rx: [Double]
        public let tx: [Double]
    }

    /// `nil`：快照没有提供可用接口列表（缺键、`null`、非数组，或所有行都无效）。
    /// `[]`：快照显式给出空数组。
    public let interfaces: [Interface]?
    /// 速率历史。RX/TX 是同一采集时刻的成对序列：两侧都须为数组、逐项有效且等长，
    /// 并至少含一个有效点，才作为连续历史；任一不满足整段为 `nil`，不单独剔除
    /// 一侧元素。采集端给出的零值是有效点。
    public let history: History?
    public enum InterfaceListState: Sendable, Equatable { case unavailable, empty, retained, allDropped }
    public enum HistoryState: Sendable, Equatable { case missingSegment, missingSide, malformedPoint, unpaired, empty, paired }
    public let interfaceListState: InterfaceListState
    public let listedInterfaceCount: Int?
    public let droppedInterfaceCount: Int?
    public let historyState: HistoryState

    /// 与 `Snapshot.init(from:)` 同一顶层 Decoder 初始化，后续可在快照解码时直接
    /// 接入，无需复制字段。
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        (interfaces, interfaceListState, listedInterfaceCount, droppedInterfaceCount) = Self.decodeInterfaces(values)
        (history, historyState) = Self.decodeHistory(values)
    }

    /// 是否存在任意可展示的离线证据；整段缺失时视图不留证据行。
    public var hasEvidence: Bool { interfaces != nil || history != nil }

    private static func decodeInterfaces(_ values: KeyedDecodingContainer<CodingKeys>)
        -> ([Interface]?, InterfaceListState, Int?, Int?) {
        guard var list = try? values.nestedUnkeyedContainer(forKey: .network) else {
            return (nil, .unavailable, nil, nil)
        }
        if list.isAtEnd { return ([], .empty, 0, 0) }
        var rows: [Interface] = []
        var listed = 0
        while !list.isAtEnd {
            guard let element = try? list.superDecoder() else { return (nil, .unavailable, nil, nil) }
            listed += 1
            if let row = Interface(from: element) { rows.append(row) }
        }
        return (rows.isEmpty ? nil : rows, rows.isEmpty ? .allDropped : .retained, listed, listed - rows.count)
    }

    private static func decodeHistory(_ values: KeyedDecodingContainer<CodingKeys>) -> (History?, HistoryState) {
        guard let fields = try? values.nestedContainer(keyedBy: HistoryKeys.self, forKey: .networkHistory) else {
            return (nil, .missingSegment)
        }
        guard var rxList = try? fields.nestedUnkeyedContainer(forKey: .rx),
              var txList = try? fields.nestedUnkeyedContainer(forKey: .tx) else { return (nil, .missingSide) }
        guard let rx = decodeSeries(&rxList), let tx = decodeSeries(&txList) else { return (nil, .malformedPoint) }
        guard rx.count == tx.count else { return (nil, .unpaired) }
        guard !rx.isEmpty else { return (nil, .empty) }
        return (History(rx: rx, tx: tx), .paired)
    }

    /// Reject the whole pair on a malformed point; never slide one timeline independently.
    private static func decodeSeries(_ list: inout any UnkeyedDecodingContainer) -> [Double]? {
        var points: [Double] = []
        while !list.isAtEnd {
            guard let point = try? list.decode(Double.self), point.isFinite, point >= 0 else { return nil }
            points.append(point)
        }
        return points
    }

    private enum CodingKeys: String, CodingKey {
        case network
        case networkHistory = "network_history"
    }

    private enum HistoryKeys: String, CodingKey {
        case rx = "rx_history"
        case tx = "tx_history"
    }
}
