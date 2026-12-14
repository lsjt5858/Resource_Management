import ResourceCore
import SwiftUI

struct MemoryBreakdownF046: View {
    let memory: Snapshot.Memory?

    var wiredText: String { Self.line("有线内存", memory?.wired_bytes) }
    var appText: String { Self.line("应用内存估算（驻留匿名页）", memory?.app_estimate_bytes) }

    private static func line(_ title: String, _ bytes: UInt64?) -> String {
        let display = bytes.flatMap { $0 <= UInt64(Int64.max) ? DashboardFormat.bytes($0) : nil }
        return "\(title) \(display ?? "未核实")"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(wiredText).accessibilityIdentifier("status.memory.wired")
            Text(appText)
                .help("驻留匿名页按 VM 计数估算，不等于活动监视器按 App 归属的内存，也不能与其他项目相加当作总量。")
                .accessibilityIdentifier("status.memory.appEstimate")
        }.font(.caption).foregroundStyle(.secondary)
    }
}
