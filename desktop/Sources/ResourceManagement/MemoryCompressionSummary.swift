import ResourceCore
import SwiftUI

/// F046 · 压缩内存展示判据。机器可读状态词与 Go 侧 `compression_status` 一致：
/// `ok` / `unavailable` / `missing` / `overflow`；界面层区分采集失败、缺计数、
/// 溢出与旧版未核验。只有 `ok` 且 `compressed_bytes` 非空才按已核验展示，已核验
/// 零是非空 0；旧版未标记、状态缺失或类型异常一律未核验，不把零字节当作已核验。
enum MemoryCompressionSummary: Equatable {
    case verified(UInt64)
    case unavailable   // 探针明确失败：unavailable
    case unverified    // 旧版未标记 / 状态缺失 / 合同异常
    case missing       // 压缩器计数行缺失
    case overflow      // 页数 × 页大小溢出
}

extension MemoryCompressionSummary {
    static let okStatus = "ok"

    init(memory: Snapshot.Memory?) {
        guard let mem = memory else {
            self = .unverified
            return
        }
        switch mem.compression_status {
        case "missing":
            self = .missing
        case "overflow":
            self = .overflow
        case Self.okStatus:
            guard let bytes = mem.compressed_bytes else {
                self = .unverified
                return
            }
            self = .verified(bytes)
        case "unavailable":
            self = .unavailable
        default:
            // 空状态、未知状态词、旧版未标记 schema：均未核验。
            self = .unverified
        }
    }

    var text: String {
        switch self {
        case .verified(let bytes):
            return "压缩 \(Self.bytesText(bytes))"
        case .unavailable: return "压缩：采集失败"
        case .unverified: return "压缩：未核验"
        case .missing: return "压缩：缺计数"
        case .overflow: return "压缩：溢出"
        }
    }

    /// ByteCountFormatter 只接受 Int64，大于 Int64.max 的 UInt64 不能被钳制到
    /// Int64.max。按 1024 二进制缩放，中间量走 Double，避免余数 ×100 的整数
    /// 溢出；单位使用 KiB/MiB/GiB/TiB/PiB/EiB。
    private static func bytesText(_ value: UInt64) -> String {
        let units = ["B", "KiB", "MiB", "GiB", "TiB", "PiB", "EiB"]
        var unitIndex = 0
        var divisor: UInt64 = 1
        while unitIndex < units.count - 1, value >= divisor * 1024 {
            divisor *= 1024
            unitIndex += 1
        }
        if unitIndex == 0 {
            return "\(value) B"
        }
        let scaled = Double(value) / Double(divisor)
        return String(format: "%.1f \(units[unitIndex])", scaled)
    }
}
