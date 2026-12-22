import Foundation

/// F044 · 状态快照中的硬件与运行时长证据。
///
/// 直接复用 Go `cmd/status` 已输出的 `hardware`、`uptime`、`uptime_seconds`
/// 字段：不执行新的硬件查询，也不补造缺失型号。空串、控制字符或类型不符
/// 一律视为未采集；各字段互相独立，坏值不拖垮同段好值。
public struct HardwareEvidence: Decodable, Equatable, Sendable {
    public struct Hardware: Equatable, Sendable {
        public let chipName: String?
        public let model: String?
        public let totalRAM: String?
        public let osVersion: String?
        public let diskSize: String?
        public let refreshRate: String?
    }

    public let hardware: Hardware?
    public let uptime: String?
    public let uptimeSeconds: UInt64?

    private enum CodingKeys: String, CodingKey {
        case hardware, uptime, uptimeSeconds = "uptime_seconds"
    }

    private enum HardwareKeys: String, CodingKey {
        case model, cpu_model, total_ram, disk_size, os_version, refresh_rate
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if let fields = try? values.nestedContainer(keyedBy: HardwareKeys.self, forKey: .hardware) {
            let row = Hardware(
                chipName: Self.text(try? fields.decodeIfPresent(String.self, forKey: .cpu_model)),
                model: Self.text(try? fields.decodeIfPresent(String.self, forKey: .model)),
                totalRAM: Self.text(try? fields.decodeIfPresent(String.self, forKey: .total_ram)),
                osVersion: Self.text(try? fields.decodeIfPresent(String.self, forKey: .os_version)),
                diskSize: Self.text(try? fields.decodeIfPresent(String.self, forKey: .disk_size)),
                refreshRate: Self.text(try? fields.decodeIfPresent(String.self, forKey: .refresh_rate))
            )
            hardware = row == Hardware(chipName: nil, model: nil, totalRAM: nil, osVersion: nil, diskSize: nil, refreshRate: nil) ? nil : row
        } else {
            hardware = nil
        }
        uptime = Self.text(try? values.decodeIfPresent(String.self, forKey: .uptime))
        // 100-year bound rejects overflow-shaped JSON while keeping real uptimes.
        let maxUptimeSeconds: UInt64 = 100 * 366 * 86_400
        if let seconds = try? values.decodeIfPresent(UInt64.self, forKey: .uptimeSeconds), seconds <= maxUptimeSeconds {
            uptimeSeconds = seconds
        } else {
            uptimeSeconds = nil
        }
    }

    private static func text(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else { return nil }
        return trimmed
    }
}
