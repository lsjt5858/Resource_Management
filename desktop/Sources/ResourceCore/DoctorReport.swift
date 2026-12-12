import Foundation

/// Versioned allow-listed payload. Builds in memory only: no file, clipboard, subprocess or network.
public struct DoctorReport: Encodable, Equatable, Sendable {
    public struct Usage: Encodable, Equatable, Sendable {
        public let used: UInt64
        public let total: UInt64
    }
    public let schemaVersion: Int
    public let score: Int?
    public let memoryBytes: Usage?
    public let swapBytes: Usage?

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
    }
    /// Unknown values are omitted; a verified numeric zero is never omitted.
    public func jsonData() throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
}
