import Foundation

/// Sensor evidence carried by the existing status JSON. The Mac producer does not
/// provide CPU/GPU temperatures; neither battery temperature nor a thermal level
/// can stand in for them. A positive fan value is reported, not guaranteed fresh.
public struct ThermalEvidence: Decodable, Equatable, Sendable {
    public let reportedFanRPM: Int?

    private enum Keys: String, CodingKey { case thermal }
    private enum Sensors: String, CodingKey { case fanSpeed = "fan_speed" }

    public init(from decoder: any Decoder) throws {
        let root = try decoder.container(keyedBy: Keys.self)
        let sensors = try? root.nestedContainer(keyedBy: Sensors.self, forKey: .thermal)
        let rpm = try? sensors?.decode(Int.self, forKey: .fanSpeed)
        // Go uses zero both for missing/failed collection and possibly a stopped fan.
        // A negative or unrepresentable value is never a valid rotational speed.
        reportedFanRPM = rpm.flatMap { $0 > 0 ? $0 : nil }
    }
}
