import ResourceCore
import SwiftUI

enum CleanPlanetMode: Equatable {
    case mac, ai

    var action: String { self == .mac ? "扫描 Mac" : "扫描 AI 数据" }
    var other: Self { self == .mac ? .ai : .mac }
    var note: String {
        self == .mac ? "扫描本机缓存与日志，先查看再决定清理。" : "按工具盘点 AI 数据，不读取会话正文。"
    }
}

struct CleanOrbitView<Actions: View, Extras: View>: View {
    let mode: CleanPlanetMode
    var showsAIEntry = true
    let canSwitch: Bool
    let switchMode: () -> Void
    @ViewBuilder let actions: Actions
    @ViewBuilder let extras: Extras

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let layout = PlanetLandingLayout(canvas: size)
            ZStack {
                orbitingBody(.clean, selected: mode == .mac, size: size, diameter: layout.diameter)
                if showsAIEntry || mode == .ai { orbitingBody(.ai, selected: mode == .ai, size: size, diameter: layout.diameter) }
                InterfaceText(mode.note)
                    .font(.system(size: 17, design: .serif))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white.opacity(0.74))
                    .frame(maxWidth: max(1, min(size.width - 32, 650))).position(layout.caption)
                actions.position(layout.action)
                extras.frame(maxWidth: max(1, min(size.width - 32, 650))).position(layout.extras)
            }
        }
    }

    private func orbitingBody(_ page: DesktopPage, selected: Bool, size: CGSize, diameter: CGFloat) -> some View {
        let isMoon = page == .ai
        return Button(action: { if !selected && canSwitch { switchMode() } }) {
            DashboardCenterpiece(page: page, diameter: diameter)
                .scaleEffect(selected ? 1 : 0.16)
                .frame(width: selected ? diameter : max(44, diameter * 0.16),
                       height: selected ? diameter : max(44, diameter * 0.16))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(!selected && canSwitch)
        .accessibilityHidden(selected || !canSwitch)
        .accessibilityLabel(isMoon ? "切换至 AI 数据模式" : "切换至 Mac 扫描模式")
        .accessibilityIdentifier(isMoon ? "clean.orbit.ai" : "clean.orbit.mac")
        .modifier(OrbitPosition(phase: mode == .mac ? 0 : 1, isMoon: isMoon, canvas: size))
    }
}

struct OrbitPosition: AnimatableModifier {
    nonisolated var phase: CGFloat
    let isMoon: Bool
    let canvas: CGSize

    nonisolated var animatableData: CGFloat {
        get { phase }
        set { phase = newValue }
    }

    static func point(phase: CGFloat, isMoon: Bool, canvas: CGSize) -> CGPoint {
        let t = min(1, max(0, phase))
        let bow = 4 * t * (1 - t)
        let x = isMoon ? 0.783 - 0.283 * t : 0.50 - 0.28 * t
        let y = isMoon ? 0.135 + 0.240 * t - 0.11 * bow : 0.375 + 0.285 * t + 0.08 * bow
        return CGPoint(x: canvas.width * x, y: canvas.height * y)
    }

    func body(content: Content) -> some View {
        let p = Self.point(phase: phase, isMoon: isMoon, canvas: canvas)
        content.position(x: p.x, y: p.y)
    }
}

struct LocalCleanInventoryResults: View {
    let items: [AIDataInventory.Item]

    var body: some View {
        if items.isEmpty {
            ContentUnavailableView("未找到可显示的条目", systemImage: "list.bullet.rectangle",
                                   description: Text("只检查支持的固定路径；已排除的路径不读取。这不代表本机没有其他数据。"))
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(Set(items.map(\.category))).sorted { $0.rawValue < $1.rawValue }, id: \.self) { category in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(category.rawValue).font(.headline)
                            ForEach(items.filter { $0.category == category }) { item in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(item.tool)
                                        Spacer()
                                        Text(size(item)).monospacedDigit()
                                    }
                                    Text(item.path).font(.caption.monospaced()).textSelection(.enabled)
                                    if let reason = item.reason { Text(reason).font(.caption).foregroundStyle(.orange) }
                                }
                                .padding(9).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func size(_ item: AIDataInventory.Item) -> String {
        guard let bytes = item.logicalBytes else { return "未能测量" }
        if item.state == .partial {
            return DashboardFormat.partialAggregateDescription(partialCount: 1, lowerBoundBytes: bytes)
        }
        return DashboardFormat.bytes(bytes)
    }
}

@MainActor final class LocalCleanInventoryState: ObservableObject {
    @Published private(set) var progress: AIDataInventory.Progress?
    @Published private(set) var busy = false
    @Published private(set) var items: [AIDataInventory.Item]?
    @Published private(set) var message: String?
    @Published var showingResult = false
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var rules: CandidateExclusions?
    private(set) var root: URL?
    private(set) var scope: AIDataInventory.Scope?

    func start(root: URL, scope: AIDataInventory.Scope, rules: CandidateExclusions) {
        guard !busy else { return }
        let ticket = UUID()
        generation = ticket
        self.rules = rules
        self.root = root
        self.scope = scope
        progress = nil
        busy = true
        items = nil
        message = nil
        showingResult = false
        task = Task { [weak self] in
            do {
                let result = try await AIDataInventory.scan(root, scope: scope, exclusions: rules) { [weak self] update in
                    Task { @MainActor [weak self] in
                        guard let self, self.busy, self.generation == ticket else { return }
                        if let old = self.progress, old.ordinal > update.ordinal || old.logicalBytes > update.logicalBytes { return }
                        self.progress = update
                    }
                }
                guard let self, self.generation == ticket, !Task.isCancelled else { return }
                self.items = result
                self.showingResult = true
                self.finish()
            } catch {
                guard let self, self.generation == ticket else { return }
                self.message = error is CancellationError ? "已取消扫描。" : error.localizedDescription
                self.finish()
            }
        }
    }

    enum PathAction { case copy, reveal }

    /// Bind to this result, not to whichever scan happens to be visible later.
    func pathHandler(currentRules: @escaping () -> CandidateExclusions?,
                     copy: @escaping (String) -> Bool, reveal: @escaping (URL) -> Void)
    -> (AIDataInventory.Item, PathAction) -> String {
        let ticket = generation
        return { [weak self] row, action in
            guard let self, let fresh = currentRules(), self.rules == fresh, self.generation == ticket,
                  self.showingResult, !self.busy, self.items?.contains(row) == true else { return "扫描结果已失效，请重新扫描。" }
            switch action {
            case .copy: return copy(row.path) ? "已复制路径" : "复制路径失败"
            case .reveal:
                guard let target = row.verifiedRevealURL() else { return "目录已变更或不可访问，请重新扫描。" }
                reveal(target); return "已请求在访达中显示"
            }
        }
    }

    private func finish() { busy = false; task = nil }

    func stop() {
        guard busy else { return }
        generation = UUID()
        task?.cancel()
        finish()
        message = "已取消扫描。"
    }

    func updateRules(_ value: CandidateExclusions?) {
        guard let rules, rules != value else { return }
        stop()
        self.rules = nil
        items = nil
        showingResult = false
        message = "排除规则已变更，请重新扫描。"
    }
}
