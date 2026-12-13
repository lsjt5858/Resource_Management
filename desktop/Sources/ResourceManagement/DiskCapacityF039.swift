import Darwin
import Foundation
import ResourceCore

/// The file scan sums accounted bytes; it does not measure filesystem capacity.
enum DiskCapacityF039 {
    struct Summary {
        let systemUsed: String
        let fileTotal: String
        let explanation: String
    }

    /// Total minus free filesystem blocks, not the space available to this user.
    static func read(at directory: URL) -> UInt64? {
        var info = statfs()
        guard directory.isFileURL, statfs(directory.path, &info) == 0,
              info.f_bsize > 0, info.f_blocks > 0, info.f_bfree <= info.f_blocks else { return nil }
        let (bytes, overflow) = (info.f_blocks - info.f_bfree).multipliedReportingOverflow(by: UInt64(info.f_bsize))
        return overflow ? nil : bytes
    }

    @concurrent static func readInBackground(at directory: URL) async -> UInt64? { read(at: directory) }

    static func summary(report: DiskReport?, systemUsed: UInt64?, busy: Bool, unavailable: Bool, cancelled: Bool) -> Summary {
        let system = "系统已用（文件系统统计）：" + (systemUsed.map {
            $0 == 0 ? "0 B" : ($0 <= UInt64(Int64.max) ? DashboardFormat.bytes($0) : "超出显示范围")
        } ?? (busy ? "正在读取" : "未能读取"))
        let total: String
        if busy {
            total = report == nil ? "正在测量" : "正在测量（下方为上次报告）"
        } else if cancelled {
            total = report == nil ? "测量已取消" : "测量已取消（下方为上次报告）"
        } else if unavailable {
            total = report == nil ? "无法读取目录" : "无法读取目录（下方为上次报告）"
        } else if let report {
            if report.scan_status == "complete", report.total_size >= 0 {
                let size = report.total_size == 0 ? "0 B" : DashboardFormat.scanDescription(report.scan_status, report.total_size)
                total = "\(size)（占用估算）"
            } else if report.scan_status == "partial", report.total_size > 0 {
                // Unit rounding can round up and overstate a lower bound.
                total = "至少 \(report.total_size.formatted()) B（部分）"
            } else {
                total = DashboardFormat.scanDescription(report.scan_status, report.total_size)
            }
        } else {
            total = "未开始测量"
        }
        return Summary(systemUsed: system, fileTotal: "文件合计：" + total,
                       explanation: "APFS 共享块可能让各目录分摊不同；隐藏或无权限区域可能未计入。文件合计不等于系统已用或可释放空间。")
    }
}
