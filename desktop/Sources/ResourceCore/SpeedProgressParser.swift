import Foundation

/// networkQuality redraws one line using carriage returns. Read complete records only;
/// RPM describes responsiveness, not base RTT. Only the final JSON supplies base RTT.
actor SpeedProgressParser {
    private var line: [UInt8] = []
    private var discardLine = false

    func consume(_ bytes: Data) -> NetworkMeasurements.Speed? {
        var latest: NetworkMeasurements.Speed?
        for byte in bytes {
            if byte == 13 || byte == 10 {
                if !discardLine, !line.isEmpty, let sample = Self.parse(line) { latest = sample }
                line.removeAll(keepingCapacity: true)
                discardLine = false
            } else if line.count < 1024 {
                line.append(byte)
            } else {
                discardLine = true
            }
        }
        return latest
    }

    private static func parse(_ bytes: [UInt8]) -> NetworkMeasurements.Speed? {
        let text = String(decoding: bytes, as: UTF8.self)
            .replacingOccurrences(of: "\u{1b}[2K", with: "")
        var down: Double?, up: Double?
        for part in text.components(separatedBy: " - ") {
            let fields = part.split { $0 == " " || $0 == "," }
            guard fields.count >= 3, fields[0] == "Downlink:" || fields[0] == "Uplink:",
                  let number = Double(fields[1]), number.isFinite, number >= 0 else { continue }
            let scale: Double
            switch fields[2].lowercased() {
            case "bps": scale = 1
            case "kbps": scale = 1_000
            case "mbps": scale = 1_000_000
            case "gbps": scale = 1_000_000_000
            default: continue
            }
            let bits = number * scale
            guard bits.isFinite else { continue }
            if fields[0] == "Downlink:" { down = bits } else { up = bits }
        }
        guard down != nil || up != nil else { return nil }
        return .init(down: down, up: up, latency: nil)
    }
}
