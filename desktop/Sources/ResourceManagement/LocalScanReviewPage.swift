import AppKit
import ResourceCore
import SwiftUI

struct LocalScanActivityView: View {
    let mode: CleanPlanetMode
    let progress: AIDataInventory.Progress?
    let cancel: () -> Void
    // Offline orthographic projection of NASA SVS Blue Marble (https://svs.gsfc.nasa.gov/2915/).
    private final class ResourceAnchor: NSObject {}
    static let earth: NSImage? = [Bundle.main.resourceURL, Bundle.main.bundleURL, Bundle.main.executableURL?.deletingLastPathComponent(), Bundle(for: ResourceAnchor.self).bundleURL.deletingLastPathComponent()].compactMap { $0 }.compactMap { base in
        NSImage(contentsOf: base.appendingPathComponent("ResourceManagement_ResourceManagement.bundle/ScanEarth.png"))
    }.first
    var body: some View {
        GeometryReader { proxy in
            let s = proxy.size
            ZStack {
                let diameter = min(244, s.height * 0.39, s.width * 0.32)
                Group {
                    if mode == .mac, PlanetSurface.earth.artwork == nil, PlanetSurface.earth.bundledTexture == nil, let earth = Self.earth {
                        Image(nsImage: earth).resizable().interpolation(.high).scaledToFit()
                    } else {
                        DashboardCenterpiece(page: mode == .mac ? .clean : .ai, diameter: diameter)
                    }
                }.frame(width: diameter, height: diameter).accessibilityHidden(true)
                    .position(x: s.width / 2, y: s.height * 0.39)
                VStack(spacing: 12) {
                    Text(progress.map { "扫描中 · " + DashboardFormat.bytes($0.logicalBytes) } ?? "正在开始扫描…")
                        .font(.system(size: 27, weight: .bold)).monospacedDigit()
                    HStack(spacing: 6) {
                        Circle().fill(Color.cyan).frame(width: 7, height: 7)
                        Text(progress.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "准备读取目录").lineLimit(1).truncationMode(.middle)
                        if let p = progress { Text("·  \(p.ordinal) / \(p.total)").fixedSize().monospacedDigit() }
                    }.font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    Button("取消扫描", action: cancel).buttonStyle(.link).font(.caption).accessibilityIdentifier("clean.local.cancel")
                }.frame(width: min(s.width - 48, 560)).position(x: s.width / 2, y: s.height * 0.74)
            }
        }
    }
}

/// Groups follow the reference. A directory is never counted twice, and no
/// checkbox denotes authority to delete. Unknown/partial and authored data stay locked.
enum LocalScanGroup: String, CaseIterable, Identifiable {
    case app = "App 缓存与日志", dev = "开发工具", ai = "AI 工具", leftovers = "卸载残留", system = "系统数据", manual = "手动管理"
    var id: Self { self }
    var detail: String {
        switch self {
        case .app: "指定应用和浏览器的缓存目录，不读取登录信息或浏览记录"
        case .dev: "包管理器与开发工具的本地缓存"
        case .ai: "AI 应用的缓存；对话、工作树和版本目录单独列为手动管理"
        case .leftovers: "已卸载应用留下的文件，本版扫描尚未覆盖"
        case .system: "当前用户的诊断报告；不包含系统快照和受保护的系统目录"
        case .manual: "只显示存储占用，不纳入勾选清单"
        }
    }
    static func group(_ row: AIDataInventory.Item) -> Self {
        switch row.category {
        case .appCache, .browserCache: .app
        case .developerCache: .dev
        case .cache: .ai
        case .appLogs: .system
        case .versions, .worktrees, .sessions: .manual
        }
    }
    static func eligible(_ row: AIDataInventory.Item) -> Bool { row.state == .measured && row.logicalBytes != nil && group(row) != .manual }
    static func recommended(_ rows: [AIDataInventory.Item]) -> Set<String> {
        Set(rows.filter { eligible($0) && [.app, .ai].contains(group($0)) }.map(\.id))
    }
    static func size(_ rows: [AIDataInventory.Item]) -> String {
        guard !rows.isEmpty else { return "—" }
        let sum = rows.compactMap(\.logicalBytes).reduce(UInt64(0)) { a, b in a > UInt64.max - b ? .max : a + b }
        if rows.contains(where: { $0.state != .measured }) { return sum == 0 ? "大小未核实" : "至少 " + DashboardFormat.bytes(sum) }
        return DashboardFormat.bytes(sum)
    }
}

struct LocalScanReviewPage: View {
    let items: [AIDataInventory.Item]
    let mode: CleanPlanetMode
    let close, rescan: () -> Void
    let canRescan: Bool
    @State private var selected: Set<String>
    @State private var expanded = Set<LocalScanGroup>()
    @State private var inspecting = false
    @State private var copied: String?
    typealias PathHandler = (AIDataInventory.Item, LocalCleanInventoryState.PathAction) -> String
    let pathAction: PathHandler
    @State private var pathNotice: String?
    init(items: [AIDataInventory.Item], mode: CleanPlanetMode, close: @escaping () -> Void, rescan: @escaping () -> Void, canRescan: Bool, pathAction: @escaping PathHandler) {
        self.items = items; self.mode = mode; self.close = close; self.rescan = rescan; self.canRescan = canRescan; self.pathAction = pathAction
        _selected = State(initialValue: LocalScanGroup.recommended(items))
    }
    private var chosen: [AIDataInventory.Item] { items.filter { selected.contains($0.id) && LocalScanGroup.eligible($0) } }
    private var groups: [LocalScanGroup] { mode == .mac ? LocalScanGroup.allCases : [.ai, .manual] }
    private var chosenSize: String { chosen.isEmpty ? DashboardFormat.bytes(0) : LocalScanGroup.size(chosen) }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("准备审查扫描结果").font(.system(size: 22, weight: .bold))
                Spacer()
                tool("square.on.square", "复制扫描摘要", action: copy)
                tool("arrow.clockwise", "重新扫描", action: rescan).disabled(!canRescan)
                tool("xmark.circle.fill", "返回清理首页", action: close)
            }
            HStack(spacing: 6) {
                Text(mode == .mac ? "Mac 扫描完成" : "AI 数据扫描完成")
                Text("·  \(items.count) 个目录  ·  \(items.isEmpty ? "未发现匹配条目" : LocalScanGroup.size(items))  ·  逻辑大小，不代表可释放空间")
                if let copied { Text(copied).foregroundStyle(DashboardTheme.mint) }
            }.font(.callout).foregroundStyle(.secondary).padding(.top, 5)
            ScrollView {
                VStack(spacing: 8) { ForEach(groups) { group in card(group) } }
                    .padding(.vertical, 2)
            }.padding(.top, 21)
            if let pathNotice { Text(pathNotice).font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("clean.local.pathNotice") }
            HStack(spacing: 9) {
                Text("已选 \(chosen.count) 项").fontWeight(.semibold)
                Button("全选") { selected = Set(items.filter(LocalScanGroup.eligible).map(\.id)) }
                Button("全不选") { selected.removeAll() }
                Button("推荐") { selected = LocalScanGroup.recommended(items) }
                Spacer()
                Button { inspecting = true } label: { Text("审查所选 · " + chosenSize).font(.system(size: 15, weight: .semibold)).padding(.horizontal, 23).frame(height: 39).background(.white, in: Capsule()).foregroundStyle(.black) }
                    .buttonStyle(.plain).disabled(chosen.isEmpty).opacity(chosen.isEmpty ? 0.48 : 1)
            }.font(.system(size: 13)).buttonStyle(.link).padding(.top, 12)
        }.padding(.horizontal, 24).padding(.top, 17).padding(.bottom, 14)
        .sheet(isPresented: $inspecting) {
            VStack(alignment: .leading, spacing: 12) {
                HStack { Text("所选目录").font(.title2.bold()); Spacer(); Button("完成") { inspecting = false } }
                Text("共 \(chosen.count) 项 · \(chosenSize)。这是一份只读清单，不会修改文件。").foregroundStyle(.secondary)
                LocalCleanInventoryResults(items: chosen)
            }.padding(20).frame(minWidth: 520, minHeight: 320)
        }
    }
    private func tool(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: 16)).frame(width: 26, height: 28) }
            .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(label).help(label)
    }
    private func copy() {
        let text = (mode == .mac ? "Mac" : "AI 数据") + "扫描：\(items.count) 个目录 · \(LocalScanGroup.size(items))\n已选 \(chosen.count) 项 · \(chosenSize)（只读，非可释放空间）"
        let board = NSPasteboard.general; board.clearContents(); copied = board.setString(text, forType: .string) ? "已复制" : "复制失败"
    }
    private func card(_ group: LocalScanGroup) -> some View {
        let rows = items.filter { LocalScanGroup.group($0) == group }
        let ids = Set(rows.filter(LocalScanGroup.eligible).map(\.id))
        let picked = ids.intersection(selected)
        let empty = group == .leftovers ? "未接入扫描" : (group == .manual && mode == .mac ? "请使用 AI 扫描" : "未发现匹配目录")
        let selectedSize = picked.isEmpty ? DashboardFormat.bytes(0) : LocalScanGroup.size(rows.filter { picked.contains($0.id) })
        let amount = !ids.isEmpty && picked.count != rows.count ? selectedSize + " / " + LocalScanGroup.size(rows) : LocalScanGroup.size(rows)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 13) {
                Button {
                    if !ids.isEmpty && picked == ids { selected.subtract(ids) } else { selected.formUnion(ids) }
                } label: { Image(systemName: ids.isEmpty ? "circle.dotted" : picked.isEmpty ? "square" : picked == ids ? "checkmark.square.fill" : "minus.square.fill").font(.system(size: 17)).foregroundStyle(ids.isEmpty ? Color.secondary : DashboardTheme.blue) }
                    .buttonStyle(.plain).disabled(ids.isEmpty).accessibilityLabel("选择" + group.rawValue).accessibilityValue(ids.isEmpty ? "不可选择" : picked.isEmpty ? "未选" : picked == ids ? "全选" : "部分选择")
                Button {
                    if expanded.contains(group) { expanded.remove(group) } else { expanded.insert(group) }
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) { Text(group.rawValue).font(.system(size: 14, weight: .semibold)); Text(group.detail).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary) }
                        Spacer()
                        Text(rows.isEmpty ? empty : amount).font(.system(size: 13, weight: .semibold)).foregroundStyle(rows.isEmpty ? Color.secondary : DashboardTheme.blue)
                        Image(systemName: expanded.contains(group) ? "chevron.up" : "chevron.down").foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(group.rawValue + (expanded.contains(group) ? "，收起" : "，展开"))
            }.padding(.horizontal, 14).padding(.vertical, 9).frame(minHeight: 57)
            if expanded.contains(group) {
                Divider()
                if rows.isEmpty { Text(empty).font(.caption).foregroundStyle(.secondary).padding(12) }
                ForEach(rows) { row in
                    HStack(alignment: .top, spacing: 10) {
                        Toggle("选择 " + row.tool, isOn: Binding(get: { selected.contains(row.id) }, set: { if $0 && LocalScanGroup.eligible(row) { selected.insert(row.id) } else { selected.remove(row.id) } })).toggleStyle(.checkbox).labelsHidden().disabled(!LocalScanGroup.eligible(row))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.tool)
                            Text(row.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            if let reason = row.reason { Text(reason).font(.caption).foregroundStyle(.orange) }
                            HStack(spacing: 12) {
                                Button("复制路径") { pathNotice = pathAction(row, .copy) }
                                Button("在访达中显示") { pathNotice = pathAction(row, .reveal) }.disabled(row.state == .unavailable)
                            }.font(.caption).buttonStyle(.link)
                        }
                        Spacer(); Text(LocalScanGroup.size([row])).font(.caption).monospacedDigit()
                    }.padding(.horizontal, 15).padding(.vertical, 7)
                }
            }
        }.background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 11)).overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(.white.opacity(0.045)).allowsHitTesting(false) }
    }
}
