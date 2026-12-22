import Foundation

/// Describes the status payload, not fan presence, freshness or a stopped motor.
public enum FanSpeedReading: Equatable, Sendable {
    case missing, zeroUnverified, invalid, reported(rpm: Int)
}

public struct ThermalEvidence: Decodable, Equatable, Sendable {
    public let fanSpeedReading: FanSpeedReading
    /// Reported CPU/GPU temperature in Celsius. Go writes 0 when no sensor
    /// reading was collected, so 0 and out-of-range values stay unavailable.
    public let cpuTempCelsius: Double?
    public let gpuTempCelsius: Double?
    /// Compatibility view: only a positive reported integer is a usable RPM.
    public var reportedFanRPM: Int? {
        if case .reported(let rpm) = fanSpeedReading { return rpm }
        return nil
    }
    private enum Keys: String, CodingKey { case thermal }
    private enum Sensors: String, CodingKey {
        case fanSpeed = "fan_speed"
        case cpuTemp = "cpu_temp"
        case gpuTemp = "gpu_temp"
    }
    public init(from decoder: any Decoder) throws {
        let root = try decoder.container(keyedBy: Keys.self)
        guard root.contains(.thermal), (try? root.decodeNil(forKey: .thermal)) == false else {
            fanSpeedReading = .missing
            cpuTempCelsius = nil
            gpuTempCelsius = nil
            return
        }
        guard let sensors = try? root.nestedContainer(keyedBy: Sensors.self, forKey: .thermal) else {
            fanSpeedReading = .invalid
            cpuTempCelsius = nil
            gpuTempCelsius = nil
            return
        }
        cpuTempCelsius = Self.temperature(try? sensors.decodeIfPresent(Double.self, forKey: .cpuTemp))
        gpuTempCelsius = Self.temperature(try? sensors.decodeIfPresent(Double.self, forKey: .gpuTemp))
        guard sensors.contains(.fanSpeed), (try? sensors.decodeNil(forKey: .fanSpeed)) == false else { fanSpeedReading = .missing; return }
        guard let rpm = try? sensors.decode(Int.self, forKey: .fanSpeed), rpm >= 0 else { fanSpeedReading = .invalid; return }
        fanSpeedReading = rpm == 0 ? .zeroUnverified : .reported(rpm: rpm)
    }

    private static func temperature(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0, value <= 120 else { return nil }
        return value
    }
}
