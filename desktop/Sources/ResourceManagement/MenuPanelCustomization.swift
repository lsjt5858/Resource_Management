import Foundation
import ResourceCore

/// One local preference shared by the settings tab and the in-app status panel.
struct MenuPanelCustomization: RawRepresentable, Equatable {
    static let preferenceKey = "statusPanel.customization"
    static let selectionLimit = 4
    private static let preset: [Indicator] = [.cpu, .memory, .startupVolume, .health]
    static let standard = Self(isEnabled: false, layout: .grid, indicators: preset)

    enum Layout: String, CaseIterable {
        case row, grid

        var title: String {
            switch self {
            case .row: "单行"
            case .grid: "2 × 2"
            }
        }
    }

    enum Indicator: String, CaseIterable {
        case cpu, memory, startupVolume, health, battery

        var title: String {
            switch self {
            case .cpu: "CPU 占用"
            case .memory: "内存占用"
            case .startupVolume: "启动卷占用"
            case .health: "健康分"
            case .battery: "电池电量"
            }
        }

        func reading(in snapshot: Snapshot?) -> Double? {
            let reading: Double? = switch self {
            case .cpu: snapshot?.cpu?.usage
            case .memory: snapshot?.memory?.used_percent
            case .startupVolume: snapshot?.disks?.first(where: { $0.mount == "/" })?.used_percent
            case .health: snapshot?.health_score
            case .battery: snapshot?.batteryEvidence.batteries?.first?.percent
            }
            guard let reading, (0...100).contains(reading) else { return nil }
            return reading
        }
    }

    var isEnabled: Bool
    var layout: Layout
    private(set) var indicators: [Indicator]

    var columnCount: Int { layout == .row ? indicators.count : 2 }

    init(isEnabled: Bool, layout: Layout, indicators: [Indicator]) {
        self.isEnabled = isEnabled
        self.layout = layout
        var seen = Set<Indicator>()
        var selection = [Indicator]()
        for indicator in indicators where seen.insert(indicator).inserted {
            selection.append(indicator)
            if selection.count == Self.selectionLimit { break }
        }
        self.indicators = selection.isEmpty ? Self.preset : selection
    }

    func canToggle(_ indicator: Indicator) -> Bool {
        indicators.contains(indicator) ? indicators.count > 1 : indicators.count < Self.selectionLimit
    }

    mutating func toggle(_ indicator: Indicator) {
        guard canToggle(indicator) else { return }
        if let index = indicators.firstIndex(of: indicator) {
            indicators.remove(at: index)
        } else {
            indicators.append(indicator)
        }
    }

    // Require explicit opt-in. Invalid or old data without the flag falls back
    // through AppStorage to the original panel; unfamiliar IDs can be skipped.
    private struct Payload: Codable {
        let isEnabled: Bool
        let layout: String?
        let indicators: [String]?
    }

    init?(rawValue: String) {
        guard let payload = try? JSONDecoder().decode(Payload.self, from: Data(rawValue.utf8)) else { return nil }
        self.init(
            isEnabled: payload.isEnabled,
            layout: payload.layout.flatMap(Layout.init(rawValue:)) ?? .grid,
            indicators: (payload.indicators ?? []).compactMap(Indicator.init(rawValue:))
        )
    }

    var rawValue: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let payload = Payload(isEnabled: isEnabled, layout: layout.rawValue, indicators: indicators.map(\.rawValue))
        guard let data = try? encoder.encode(payload) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}
