import ResourceCore
import SwiftUI

/// Original dark palette for the main window. Hue follows the primary
/// surface; values are chosen for the reference layout only, not copied from
/// any official artwork.
enum DashboardTheme {
    static func background(_ page: DesktopPage) -> Color {
        switch page.primary {
        case .clean: Color(red: 0.122, green: 0.145, blue: 0.212)
        case .apps: Color(red: 0.227, green: 0.137, blue: 0.149)
        case .optimize: Color(red: 0.196, green: 0.188, blue: 0.173)
        case .disk: Color(red: 0.231, green: 0.165, blue: 0.114)
        case .status: Color(red: 0.227, green: 0.224, blue: 0.133)
        default: Color(red: 0.149, green: 0.149, blue: 0.169)
        }
    }

    static func accent(_ page: DesktopPage) -> Color {
        switch page.primary {
        case .clean: Color(red: 0.36, green: 0.52, blue: 0.86)
        case .apps: Color(red: 0.86, green: 0.45, blue: 0.48)
        case .optimize: Color(red: 0.78, green: 0.72, blue: 0.62)
        case .disk: Color(red: 0.90, green: 0.62, blue: 0.32)
        case .status: Color(red: 0.78, green: 0.78, blue: 0.42)
        default: Color(red: 0.55, green: 0.62, blue: 0.72)
        }
    }
}

/// Native-drawn centerpiece: a shaded sphere with an orbital ring. No photo,
/// no official brand mark, no cropped reference image.
struct DashboardCenterpiece: View {
    let accent: Color

    var body: some View {
        ZStack {
            Circle()
                .fill(accent.opacity(0.18))
                .frame(width: 280, height: 280)
            Circle()
                .fill(
                    RadialGradient(
                        colors: [accent.opacity(0.95), accent.opacity(0.35), Color(red: 0.10, green: 0.10, blue: 0.12)],
                        center: .topLeading,
                        startRadius: 12,
                        endRadius: 130
                    )
                )
                .frame(width: 190, height: 190)
            Ellipse()
                .stroke(accent.opacity(0.35), lineWidth: 1.5)
                .frame(width: 270, height: 92)
                .rotationEffect(.degrees(-18))
            Circle()
                .fill(accent.opacity(0.8))
                .frame(width: 10, height: 10)
                .offset(x: 96, y: -34)
        }
        .accessibilityHidden(true)
    }
}

/// Mark attached to deterministic data used only in preview/offscreen mode.
struct SampleBadge: View {
    var body: some View {
        Text("预览样例")
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(EdgeInsets(top: 5, leading: 12, bottom: 5, trailing: 12))
            .background(Capsule().strokeBorder(.secondary.opacity(0.35)))
            .accessibilityLabel("预览样例数据")
    }
}

enum DashboardFormat {
    static func percent(_ value: Double?) -> String {
        value.map { ($0 / 100).formatted(.percent.precision(.fractionLength(1))) } ?? "未采集"
    }

    static func bytes(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .file)
    }

    /// 部分读取聚合卡口径：
    /// - 没有任何 partial 条目：不适用，不表述为扫描不完整；
    /// - 有 partial 条目但拿不到正向下界：精确文案「扫描不完整，大小未核实」；
    /// - 上界超出 Int64.max：保留既有「超出显示范围」告警；
    /// - 有正向下界：保留「至少 …」。
    static func partialAggregateDescription(partialCount: Int, lowerBoundBytes: UInt64) -> String {
        guard partialCount > 0 else { return "不适用" }
        guard lowerBoundBytes > 0 else { return "扫描不完整，大小未核实" }
        if lowerBoundBytes > UInt64(Int64.max) { return "超出显示范围" }
        return "至少 \(bytes(lowerBoundBytes))"
    }

    static func scanDescription(_ state: String, _ value: Int64) -> String {
        switch state {
        case "complete":
            // 完整实测的真零（0 B）保留，不并入未测得口径。
            return ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
        case "partial":
            // 部分读取拿不到正向下界时不显示“至少 0 B”；正向下界原样保留。
            guard value > 0 else { return "扫描不完整，大小未核实" }
            return "至少 \(ByteCountFormatter.string(fromByteCount: value, countStyle: .file))（部分）"
        default:
            return "未能测量"
        }
    }
}

/// Deterministic preview fixtures. Decoded from JSON because the ResourceCore
/// structs expose their fields as public constants, not a public constructor.
/// These are never used outside `preview == true`.
enum PreviewSample {
    private static let snapshotJSON = """
    {
      "cpu": { "usage": 32.4, "logical_cpu": 10, "per_core": [12.0, 18.0, 9.0, 7.0, 6.0, 5.0, 4.0, 3.0, 2.0, 1.5] },
      "memory": { "total": 17179869184, "used": 11865767936, "available": 5314101248, "used_percent": 69.1 },
      "disks": [ { "mount": "/", "device": "disk3s1", "used": 280100000000, "total": 494300000000, "used_percent": 56.7 } ],
      "health_score": 87.0,
      "collected_at": "预览样例快照"
    }
    """

    private static let appsJSON = """
    [
      { "name": "预览样例 · 编辑器", "bundle_id": "dev.example.preview.editor", "source": "应用", "uninstall_name": "", "path": "/Applications/PreviewEditor.app", "size": "812 MB" },
      { "name": "预览样例 · 终端", "bundle_id": "dev.example.preview.terminal", "source": "应用", "uninstall_name": "", "path": "/Applications/PreviewTerminal.app", "size": "96 MB" },
      { "name": "预览样例 · 笔记", "bundle_id": "dev.example.preview.notes", "source": "应用", "uninstall_name": "", "path": "/Applications/PreviewNotes.app", "size": "320 MB" }
    ]
    """

    static func snapshot() -> Snapshot? {
        try? JSONDecoder().decode(Snapshot.self, from: Data(snapshotJSON.utf8))
    }

    static func applications(includeUnknownCapacity: Bool = false) -> [InstalledApp] {
        let json = includeUnknownCapacity
            ? appsJSON.replacingOccurrences(of: "\"96 MB\"", with: "\"N/A\"")
            : appsJSON
        return (try? JSONDecoder().decode([InstalledApp].self, from: Data(json.utf8))) ?? []
    }
}
