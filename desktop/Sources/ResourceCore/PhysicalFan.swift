import Foundation
import CryptoKit

public struct PhysicalFan: Decodable, Equatable, Identifiable, Sendable {
    public enum ControlMode: String, Equatable, Sendable {
        case auto, manual, system, unknown
    }

    public let id: Int, rpm: Int, target: Int, minimum: Int, maximum: Int
    public let mode: String, readable: Bool
    /// Raw SMC mode byte when the unprivileged probe could read it: 0=auto, 1=manual, 3=system.
    public var rawMode: Int? = nil

    enum CodingKeys: String, CodingKey {
        case id, rpm, mode
        case target = "target_rpm", minimum = "min_rpm", maximum = "max_rpm", readable = "tach_readable"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        rpm = try container.decode(Int.self, forKey: .rpm)
        target = try container.decode(Int.self, forKey: .target)
        minimum = try container.decode(Int.self, forKey: .minimum)
        maximum = try container.decode(Int.self, forKey: .maximum)
        mode = try container.decode(String.self, forKey: .mode)
        readable = try container.decode(Bool.self, forKey: .readable)
        rawMode = nil
    }

    public var measuredRPM: Int? { readable && rpm >= 0 ? rpm : nil }
    /// Display speed, deliberately scaled down so an actual RPM value remains legible.
    public var visualTurnsPerSecond: Double {
        guard let measuredRPM, measuredRPM > 0 else { return 0 }
        return min(3.5, Double(measuredRPM) / 1200)
    }

    /// mactop reports only "auto"/"manual" and collapses System Mode (3) into "auto".
    /// Prefer the raw byte when the probe succeeded; fall back to mactop's string.
    public var controlMode: ControlMode {
        if let rawMode {
            switch rawMode {
            case 0: return .auto
            case 1: return .manual
            case 3: return .system
            default: return .unknown
            }
        }
        switch mode {
        case "auto": return .auto
        case "manual": return .manual
        default: return .unknown
        }
    }

    public func withRawMode(_ value: Int?) -> Self {
        var copy = self
        copy.rawMode = value
        return copy
    }

    public static func decode(_ data: Data) throws -> [Self] {
        let rows = try JSONDecoder().decode([Self].self, from: data)
        guard rows.count <= 16, Set(rows.map(\.id)).count == rows.count,
              rows.allSatisfy({ (0..<16).contains($0.id) && $0.rpm >= 0 && $0.maximum >= 0 }) else { throw CLIError.invalidJSON }
        return rows.sorted { $0.id < $1.id }
    }
}

public enum PhysicalFanEngine {
    // Official mactop 2.1.8, darwin/arm64; check the executable, not only the archive.
    public static let digest = "ece3aa0a71c485f5f2a4c74205fe21d6ad0f8c6541076e6246b8807f0510a066"
    public static func verified(_ url: URL) throws -> Bool {
        let d = try Data(contentsOf: url, options: .mappedIfSafe)
        return SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() == digest
    }
    public static func sample(_ url: URL) async throws -> [PhysicalFan] {
        let r = try await BoundedReadCommand.run(url, arguments: ["--fan-status"], timeout: 5, cap: 16384)
        guard r.status == 0 else { throw CLIError.failed(r.status) }
        let fans = try PhysicalFan.decode(r.stdout)
        let rawModes = AppleSMCFanModeReader.readModes(for: fans.map(\.id))
        return fans.map { $0.withRawMode(rawModes[$0.id]) }
    }
}
