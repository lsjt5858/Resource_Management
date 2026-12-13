import Foundation

/// Versioned allow-listed payload. Builds in memory only: no file, clipboard, subprocess or network.
public struct DoctorReport: Encodable, Equatable, Sendable {
    public struct Usage: Encodable, Equatable, Sendable {
        public let used: UInt64
        public let total: UInt64
    }
    public enum Pressure: String, Encodable, Sendable {
        case normal, warn, critical
    }

    public let schemaVersion: Int
    public let score: Int?
    public let memoryBytes: Usage?
    public let swapBytes: Usage?
    public let memoryPressure: Pressure?
    public let rootVolumeRemainingBytes: UInt64?
    public let verifiedScoreFindings: Int?

    public init(snapshot: Snapshot) {
        schemaVersion = 1
        score = snapshot.health_score.flatMap(Int.init(exactly:)).flatMap { (0...100).contains($0) ? $0 : nil }
        let m = snapshot.memory
        if let total = m?.total, total > 0, let used = m?.used, used <= total {
            memoryBytes = Usage(used: used, total: total)
        } else { memoryBytes = nil }
        if m?.swap_available == true, let total = m?.swap_total, let used = m?.swap_used, used <= total {
            swapBytes = Usage(used: used, total: total)
        } else { swapBytes = nil }
        memoryPressure = m?.pressure.flatMap(Pressure.init(rawValue:))

        let root = snapshot.disks?.filter { $0.mount == "/" }
        if let root, root.count == 1, let disk = root.first, disk.total > 0, disk.used <= disk.total {
            rootVolumeRemainingBytes = disk.total - disk.used
        } else { rootVolumeRemainingBytes = nil }

        // Do not copy the backend messages, path strings or raw factor keys.
        // This count describes matching score evidence, not a separate inspection.
        let breakdown = snapshot.healthBreakdown
        let measured = breakdown.factors.filter {
            $0.state == .available && ["ok", "warn", "danger"].contains($0.severity)
        }
        if breakdown.state == .ready, !measured.isEmpty {
            verifiedScoreFindings = measured.count { $0.severity == "warn" || $0.severity == "danger" }
        } else { verifiedScoreFindings = nil }
    }
    /// Unknown values are omitted; a verified numeric zero is never omitted.
    public func jsonData() throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
}
