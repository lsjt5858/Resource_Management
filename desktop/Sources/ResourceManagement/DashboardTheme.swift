import ResourceCore
import SwiftUI

/// Original dark palette for the main window. Hue follows the primary
/// surface; values are chosen for the reference layout only, not copied from
/// any official artwork.
enum DashboardTheme {
    static func background(_ page: DesktopPage) -> LinearGradient {
        let palette: (UInt32, UInt32)
        switch page {
        case .ai: palette = (0x21343c, 0x172229)
        default:
            switch page.primary {
            case .clean: palette = (0x263150, 0x1e2336)
            case .apps: palette = (0x3f1e1d, 0x2b191c)
            case .optimize: palette = (0x3b3634, 0x292527)
            case .disk: palette = (0x502b14, 0x332018)
            case .status: palette = (0x4c3b15, 0x2d2619)
            default: palette = (0x30323a, 0x202127)
            }
        }
        return LinearGradient(stops: [.init(color: color(palette.0), location: 0),
                                      .init(color: color(palette.1), location: 0.54)],
                              startPoint: .top, endPoint: .bottom)
    }

    static func color(_ rgb: UInt32) -> Color {
        Color(red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255,
              blue: Double(rgb & 255) / 255)
    }

    static let mint = color(0x68d5ae)
    static let blue = color(0x75aff7)
    static let amber = color(0xe9bc7a)
    static let line = Color.white.opacity(0.09)
    static let surface = Color.white.opacity(0.055)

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

/// Stop decorative redraws while the owning route is fully covered by another panel.
private enum DashboardDecorationVisibleKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var dashboardDecorationVisible: Bool {
        get { self[DashboardDecorationVisibleKey.self] }
        set { self[DashboardDecorationVisibleKey.self] = newValue }
    }
}

/// Original animated surface with a procedural static fallback if a texture is unavailable.
struct DashboardCenterpiece: View {
    let page: DesktopPage
    let diameter: CGFloat
    var previewPhase: Double? = nil

    private var palette: (UInt32, UInt32, UInt32) {
        switch page {
        case .clean: (0x526eef, 0x254b9e, 0x77ead1)
        case .disk: (0xffddac, 0xa86a42, 0xffedd5)
        case .ai: (0xbacfd1, 0x4e6870, 0xe6f8e9)
        default: (0xc9c5be, 0x747270, 0xf3eae0)
        }
    }

    var body: some View {
        let surface = PlanetSurface(page: page)
        let artwork = surface.artwork
        let texture = artwork == nil ? surface.bundledTexture : artwork?.texture
        if artwork != nil || texture != nil {
            PlanetRotation(texture: texture, still: artwork?.still, renderDiameter: diameter, previewPhase: previewPhase)
                .background { Circle().fill(DashboardTheme.accent(page).opacity(0.26)).blur(radius: diameter * 0.16) }
                .frame(width: diameter, height: diameter)
                .accessibilityHidden(true)
        } else {
            fallback
        }
    }

    private var fallback: some View {
        let (light, mid, highlight) = palette
        let edge = DashboardTheme.color(highlight)
        return ZStack {
            Circle().fill(DashboardTheme.color(mid).opacity(0.30)).blur(radius: diameter * 0.19)
                .padding(diameter * 0.04)
            Circle().fill(RadialGradient(colors: [DashboardTheme.color(light), DashboardTheme.color(mid)],
                                         center: .init(x: 0.25, y: 0.30), startRadius: 0, endRadius: diameter * 0.83))
            texture(tint: edge).clipShape(Circle())
            Circle().fill(RadialGradient(stops: [.init(color: .clear, location: 0.27),
                                                .init(color: .black.opacity(0.12), location: 0.57),
                                                .init(color: .black.opacity(0.80), location: 1)],
                                         center: .init(x: 0.27, y: 0.29), startRadius: 0, endRadius: diameter * 0.87))
            Circle().strokeBorder(LinearGradient(colors: [edge.opacity(0.75), edge.opacity(0.13), .clear],
                                                startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }

    private func texture(tint: Color) -> some View {
        Canvas { context, size in
            let d = size.width
            if page == .clean || page == .disk {
                // Layer uneven flow bands; their positions curve around the globe.
                for line in 0..<76 {
                    let base = CGFloat(line) / 75
                    var path = Path()
                    for step in 0...64 {
                        let x = CGFloat(step) / 64
                        let y = base + (base - 0.52) * sin(x * .pi) * 0.33
                            + sin(x * 11 + base * 28) * (page == .clean ? 0.049 : 0.016)
                            + sin(x * 32 + base * 14) * 0.013 + sin(x * 58 - base * 24) * 0.003
                        let point = CGPoint(x: x * d, y: y * d)
                        if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                    let opacity = grain(line, 3) * (page == .clean ? 0.34 : 0.60)
                    context.stroke(path, with: .color((line % 4 == 0 ? Color.black : tint).opacity(opacity)),
                                   style: StrokeStyle(lineWidth: d * (0.004 + grain(line, 9) * 0.018), lineCap: .round))
                }
            } else {
                for i in 0..<66 {
                    let x = grain(i, 2), y = grain(i, 5)
                    let w = d * (0.018 + pow(grain(i, 8), 4) * 0.19)
                    let rect = CGRect(x: x * d, y: y * d, width: w, height: w * (0.56 + grain(i, 1) * 0.42))
                    let crater = Path(ellipseIn: rect)
                    context.fill(crater, with: .radialGradient(.init(colors: [.black.opacity(0.23), .black.opacity(0.08), .clear]),
                                                              center: CGPoint(x: rect.midX, y: rect.midY), startRadius: 0, endRadius: w / 2))
                    context.stroke(crater, with: .linearGradient(.init(colors: [.black.opacity(0.23), .clear, tint.opacity(0.31)]),
                                                                 startPoint: rect.origin, endPoint: CGPoint(x: rect.maxX, y: rect.maxY)), lineWidth: d * 0.006)
                }
            }
            for i in 0..<2600 {
                let w = 0.35 + grain(i, 37) * 1.8
                let rect = CGRect(x: grain(i, 11) * d, y: grain(i, 21) * d, width: w, height: w * 0.75)
                context.fill(Path(ellipseIn: rect), with: .color((i % 2 == 0 ? tint : Color.black).opacity(grain(i, 17) * 0.23)))
            }
        }
    }

    private func grain(_ index: Int, _ salt: Int) -> CGFloat {
        var key = UInt64(index + 1) &* 0x9e3779b97f4a7c15 &+ UInt64(salt)
        key = (key ^ (key >> 30)) &* 0xbf58476d1ce4e5b9
        key = (key ^ (key >> 27)) &* 0x94d049bb133111eb
        return CGFloat((key ^ (key >> 31)) & 0xffff) / 65535
    }
}

/// Geometry measured from the 1200 × 768 pt reference window, relative to
/// the content below the navigation bar. Secondary actions do not move the CTA.
struct PlanetLandingLayout {
    let canvas: CGSize
    var diameter: CGFloat { min(244, canvas.width * 0.28, canvas.height * 0.39) }
    var center: CGPoint { point(y: 0.375) }
    var caption: CGPoint { point(y: 0.705) }
    var action: CGPoint { point(y: 0.799) }
    var extras: CGPoint { point(y: 0.881) }
    func point(y: CGFloat) -> CGPoint { CGPoint(x: canvas.width / 2, y: canvas.height * y) }
}

struct DashboardHero<Actions: View, Extras: View>: View {
    let page: DesktopPage
    let note: String
    @ViewBuilder let actions: Actions
    @ViewBuilder let extras: Extras

    var body: some View {
        GeometryReader { geometry in
            let layout = PlanetLandingLayout(canvas: geometry.size)
            ZStack {
                DashboardCenterpiece(page: page, diameter: layout.diameter).position(layout.center)
                if page == .clean {
                    DashboardCenterpiece(page: .ai, diameter: layout.diameter * 0.164)
                        .position(x: geometry.size.width * 0.783, y: geometry.size.height * 0.135)
                }
                Text(note)
                    .font(.system(size: 17, design: .serif))
                    .foregroundStyle(.white.opacity(0.74)).multilineTextAlignment(.center)
                    .frame(maxWidth: max(1, min(geometry.size.width - 32, 650)))
                    .position(layout.caption)
                actions.position(layout.action)
                extras.frame(maxWidth: max(1, min(geometry.size.width - 32, 650))).position(layout.extras)
            }
        }
    }
}

extension DashboardHero where Extras == EmptyView {
    init(page: DesktopPage, note: String, @ViewBuilder actions: () -> Actions) {
        self.init(page: page, note: note, actions: actions, extras: { EmptyView() })
    }
}

struct DashboardHeroButtonStyle: ButtonStyle {
    var sampleAppearance = false
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let filled = isEnabled || sampleAppearance
        return configuration.label
            .font(.system(size: 14, weight: .semibold))
            .frame(width: 236, height: 46)
            .foregroundStyle(filled ? Color.black.opacity(0.9) : Color.white.opacity(0.70))
            .background(filled ? Color.white.opacity(hovered ? 0.88 : 0.97) : DashboardTheme.surface, in: Capsule())
            .overlay { if !filled { RoundedRectangle(cornerRadius: 23).strokeBorder(DashboardTheme.line) } }
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .onHover { hovered = isEnabled && $0 }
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
      "hardware": { "model": "MacBook Pro", "cpu_model": "Apple M1 Pro", "total_ram": "32.0 GB", "os_version": "macOS 15.7.3" },
      "uptime": "1d 9h",
      "uptime_seconds": 120012,
      "cpu": { "usage": 32.4, "logical_cpu": 10, "p_core_count": 8, "e_core_count": 2,
               "load1": 1.2, "load5": 1.1, "load15": 0.9,
               "per_core": [12.0, 18.0, 9.0, 7.0, 6.0, 5.0, 4.0, 3.0, 2.0, 1.5] },
      "gpu": [ { "name": "Apple M1 Pro", "usage": 3.0, "core_count": 16, "memory_used": 512 } ],
      "thermal": { "cpu_temp": 58, "gpu_temp": 55, "battery_temp": 30.5, "system_power": 18.9, "adapter_power": 90 },
      "memory": { "total": 34359738368, "used": 26600000000, "available": 7759738368, "used_percent": 77.4,
                  "swap_available": true, "swap_used": 7460000000, "swap_total": 8589934592, "pressure": "warn",
                  "compression_status": "ok", "compressed_bytes": 1073741824,
                  "wired_bytes": 4294967296, "app_estimate_bytes": 8589934592 },
      "batteries": [ { "percent": 100, "status": "charged", "health": "Good", "cycle_count": 307, "capacity": 83 } ],
      "disks": [ { "mount": "/", "device": "/dev/disk3s3s1", "used": 224607308736, "total": 494384795648,
                   "used_percent": 46.0, "fstype": "apfs", "external": false, "smart_status": "verified",
                   "free": 200000000000, "available": 268000000000, "purgeable": 3000000000 } ],
      "network": [ { "name": "en0", "rx_rate_mbs": 1.2, "tx_rate_mbs": 0.3, "ip": "192.0.2.10" } ],
      "network_history": {
        "rx_history": [0.4, 0.55, 0.8, 1.6, 1.1, 0.7, 0.65, 0.9, 1.4, 1.2, 0.85, 0.6, 0.75, 1.35, 1.25, 0.95, 1.2],
        "tx_history": [0.18, 0.2, 0.26, 0.52, 0.4, 0.25, 0.22, 0.3, 0.46, 0.38, 0.28, 0.21, 0.24, 0.42, 0.36, 0.29, 0.3]
      },
      "health_score": 87.0,
      "health_score_msg": "Good: Memory Pressure",
      "collected_at": "预览样例快照",
      "process_collected_at": "2026-12-10T12:00:00Z",
      "process_stale": false,
      "processes": [
        { "pid": 240, "ppid": 1, "name": "预览样例 · 浏览器", "cpu": 36.1, "memory_bytes": 536870912 },
        { "pid": 302, "ppid": 1, "name": "预览样例 · 编辑器", "cpu": 12.7, "memory_bytes": 268435456 },
        { "pid": 640, "ppid": 1, "name": "预览样例 · 服务", "cpu": 4.5, "memory_bytes": 67108864 },
        { "pid": 644, "ppid": 1, "name": "预览样例 · 同步", "cpu": 0.0, "memory_bytes": 16777216 }
      ]
    }
    """

    private static let appsJSON = """
    [
      { "name": "预览样例 · 编辑器", "bundle_id": "dev.example.preview.editor", "source": "应用", "uninstall_name": "", "path": "/Applications/PreviewEditor.app", "size": "812 MB" },
      { "name": "预览样例 · 终端", "bundle_id": "dev.example.preview.terminal", "source": "应用", "uninstall_name": "", "path": "/Applications/PreviewTerminal.app", "size": "96 MB" },
      { "name": "预览样例 · 笔记", "bundle_id": "dev.example.preview.notes", "source": "应用", "uninstall_name": "", "path": "/Applications/PreviewNotes.app", "size": "320 MB" },
      { "name": "预览样例 · 设计工具", "bundle_id": "dev.example.preview.design", "source": "应用", "uninstall_name": "", "path": "/Applications/PreviewDesign.app", "size": "2.55 GB" }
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
