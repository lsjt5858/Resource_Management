import Foundation

/// A named row in the CLI's Bluetooth snapshot, not a complete device inventory.
public struct BluetoothAccessory: Sendable {
    public enum Component: String, CaseIterable, Sendable {
        case device = ""
        case main = "Main"
        case left = "Left"
        case right = "Right"
        case chargingCase = "Case"
    }

    public struct Reading: Sendable, Equatable {
        public let component: Component
        public let percent: Int
    }

    public let name: String
    /// Connection state reported by the source; malformed or missing is unknown.
    public let connected: Bool?
    /// Only explicit, valid readings. `nil` means no usable battery percentage.
    public let battery: [Reading]?

    private enum CodingKeys: String, CodingKey { case name, connected, battery }

    static func decodeList(_ input: any UnkeyedDecodingContainer) -> [Self]? {
        var list = input
        if list.isAtEnd { return [] }
        let singleton = list.count == 1
        var accessories: [Self] = []
        while !list.isAtEnd {
            guard let element = try? list.superDecoder() else { return nil }
            guard let fields = try? element.container(keyedBy: CodingKeys.self),
                  let rawName = try? fields.decode(String.self, forKey: .name) else { continue }
            let connected = try? fields.decode(Bool.self, forKey: .connected)
            let rawBattery = try? fields.decode(String.self, forKey: .battery)
            // The Go collector uses singleton rows for these two different outcomes.
            if singleton, connected == false, rawBattery == "" {
                if rawName == "No Bluetooth info" { return nil }
                if rawName == "No devices" { return [] }
            }
            guard let name = displayName(rawName) else { continue }
            accessories.append(Self(name: name, connected: connected, battery: readings(from: rawBattery)))
        }
        return accessories.isEmpty ? nil : accessories
    }

    private static func displayName(_ rawName: String) -> String? {
        let name = rawName.trimmingCharacters(in: .whitespaces)
        // bluetoothctl may put an address in `name` when it has no display name.
        let addressPlaceholder = /(?:(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}(?: \((?:public|random)\))?|(?:[0-9A-Fa-f]{2}-){5}[0-9A-Fa-f]{2})/
        guard !name.isEmpty, name.wholeMatch(of: addressPlaceholder) == nil,
              rawName.rangeOfCharacter(from: .newlines) == nil,
              !rawName.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return nil }
        return name
    }

    private static func readings(from raw: String?) -> [Reading]? {
        guard let raw, !raw.isEmpty else { return nil }
        let percentage = /([0-9]{1,3})%/
        var seen: Set<Component> = []
        var levels: [Component: Int] = [:]
        for (index, part) in raw.components(separatedBy: ", ").enumerated() {
            let component: Component
            let text: Substring
            if let space = part.firstIndex(of: " ") {
                guard let label = Component(rawValue: String(part[..<space])), label != .device else { continue }
                component = label
                text = part[part.index(after: space)...]
            } else {
                // Go always puts the unlabeled device reading first.
                guard index == 0 else { continue }
                component = .device
                text = part[...]
            }
            // Go emits each component at most once; a repeated label is ambiguous.
            guard seen.insert(component).inserted else {
                levels[component] = nil
                continue
            }
            guard let match = text.wholeMatch(of: percentage),
                  let percent = Int(match.1), (0...100).contains(percent) else { continue }
            levels[component] = percent
        }
        let result = Component.allCases.compactMap { component in
            levels[component].map { Reading(component: component, percent: $0) }
        }
        return result.isEmpty ? nil : result
    }
}
