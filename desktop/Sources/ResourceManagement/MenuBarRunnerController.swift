import AppKit
import Combine
import Foundation

enum MenuBarRunnerStyle: String, CaseIterable, Identifiable, Equatable, Sendable {
    case runner
    case walker
    case hare

    var id: String { rawValue }

    var title: String {
        switch self {
        case .runner: return "跑步"
        case .walker: return "行走"
        case .hare: return "兔子"
        }
    }

    var symbolName: String {
        switch self {
        case .runner: return "figure.run"
        case .walker: return "figure.walk"
        case .hare: return "hare.fill"
        }
    }
}

enum MenuBarRunnerDirection: String, CaseIterable, Identifiable, Equatable, Sendable {
    case right
    case left

    var id: String { rawValue }

    var title: String {
        switch self {
        case .right: return "向右"
        case .left: return "向左"
        }
    }
}

enum MenuBarRunnerAnimation: String, CaseIterable, Identifiable, Equatable, Sendable {
    case dynamic
    case `static`

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dynamic: return "动态"
        case .static: return "静态"
        }
    }
}

@MainActor
protocol MenuBarRunnerPresenting: AnyObject {
    var reduceMotionEnabled: Bool { get }
    var cpuLoad: Double { get }
    var idleSeconds: TimeInterval { get }
    func installStatusItem(image: NSImage, menu: NSMenu) -> Bool
    func updateImage(_ image: NSImage)
    func uninstallStatusItem()
    func openMainWindow()
}

/// F058 · 菜单栏动画形象真实控制器。
///
/// - 在菜单栏创建真实 `NSStatusItem`，菜单可打开主窗口、切换保持常亮、进入清洁屏幕与退出；
/// - 动态帧速随 CPU 负载变化（低负载更慢、高负载更快），系统减弱动态效果或长时间闲置时保持静态；
/// - 形象、方向、静态/动态与开关持久化到 `UserDefaults`；默认关闭，不自动占用菜单栏。
@MainActor
final class MenuBarRunnerController: ObservableObject {
    static let shared = MenuBarRunnerController()

    @Published private(set) var isEnabled = false
    @Published var style: MenuBarRunnerStyle {
        didSet {
            guard oldValue != style else { return }
            persist()
            refreshImageIfInstalled()
        }
    }
    @Published var direction: MenuBarRunnerDirection {
        didSet {
            guard oldValue != direction else { return }
            persist()
            refreshImageIfInstalled()
        }
    }
    @Published var animationMode: MenuBarRunnerAnimation {
        didSet {
            guard oldValue != animationMode else { return }
            persist()
            refreshImageIfInstalled()
        }
    }
    @Published private(set) var lastError: String?

    private let presenter: MenuBarRunnerPresenting
    private let defaults: UserDefaults
    private let startTimerOnEnable: Bool
    private var installed = false
    private var timer: Timer?
    private var frameIndex = 0
    private var lastToggleTime: TimeInterval = 0
    private var hasToggleBaseline = false
    private var menuTarget: MenuBarRunnerMenuTarget?

    private static let enabledKey = "menuBarRunner.enabled"
    private static let styleKey = "menuBarRunner.style"
    private static let directionKey = "menuBarRunner.direction"
    private static let animationKey = "menuBarRunner.animation"
    private static let idleThreshold: TimeInterval = 120

    init(
        presenter: MenuBarRunnerPresenting = SystemMenuBarRunnerPresenter(),
        defaults: UserDefaults = .standard,
        startTimerOnEnable: Bool = true
    ) {
        self.presenter = presenter
        self.defaults = defaults
        self.startTimerOnEnable = startTimerOnEnable
        self.style = MenuBarRunnerStyle(rawValue: defaults.string(forKey: Self.styleKey) ?? "") ?? .runner
        self.direction = MenuBarRunnerDirection(rawValue: defaults.string(forKey: Self.directionKey) ?? "") ?? .right
        self.animationMode = MenuBarRunnerAnimation(rawValue: defaults.string(forKey: Self.animationKey) ?? "") ?? .dynamic
        if defaults.bool(forKey: Self.enabledKey) {
            _ = enable(persist: false)
        }
    }

    /// 当前帧间隔：CPU 负载 0 → 0.55 秒，负载 1 → 0.13 秒。
    var currentAnimationInterval: TimeInterval {
        let load = min(max(presenter.cpuLoad, 0), 1)
        return 0.55 - 0.42 * load
    }

    var isEffectivelyStatic: Bool {
        animationMode == .static
            || presenter.reduceMotionEnabled
            || presenter.idleSeconds >= Self.idleThreshold
    }

    @discardableResult
    func enable() -> Bool {
        enable(persist: true)
    }

    func disable() {
        stopTimer()
        if installed {
            presenter.uninstallStatusItem()
        }
        installed = false
        isEnabled = false
        menuTarget = nil
        defaults.set(false, forKey: Self.enabledKey)
        lastError = nil
    }

    /// 事件推进；生产由定时器调用，测试可传入确定时间。
    func tick(now: TimeInterval) {
        guard isEnabled, installed else { return }
        if isEffectivelyStatic {
            if frameIndex != 0 {
                frameIndex = 0
                presenter.updateImage(makeFrame(index: 0))
            }
            lastToggleTime = now
            return
        }
        if lastToggleTime == 0 && !hasToggleBaseline {
            hasToggleBaseline = true
            lastToggleTime = now
            return
        }
        if now - lastToggleTime >= currentAnimationInterval {
            frameIndex = frameIndex == 0 ? 1 : 0
            lastToggleTime = now
            presenter.updateImage(makeFrame(index: frameIndex))
        }
    }

    private func enable(persist: Bool) -> Bool {
        if isEnabled && installed { return true }
        let target = MenuBarRunnerMenuTarget()
        target.onOpenMainWindow = { [weak self] in self?.presenter.openMainWindow() }
        target.onToggleKeepAwake = {
            let controller = KeepAwakeController.shared
            if controller.state.isActive {
                controller.stop()
            } else {
                _ = controller.start(target: .both, duration: .continuous)
            }
        }
        target.onStartCleanScreen = {
            let controller = CleanScreenController.shared
            if controller.state.isActive {
                controller.exit()
            } else {
                _ = controller.start(durationSeconds: nil)
            }
        }
        target.onQuit = {
            NSApp.terminate(nil)
        }
        let menu = buildMenu(target: target)
        frameIndex = 0
        guard presenter.installStatusItem(image: makeFrame(index: 0), menu: menu) else {
            lastError = "无法在菜单栏显示形象，请稍后重试。"
            return false
        }
        menuTarget = target
        installed = true
        isEnabled = true
        lastToggleTime = 0
        hasToggleBaseline = false
        lastError = nil
        if persist { defaults.set(true, forKey: Self.enabledKey) }
        startTimerIfNeeded()
        return true
    }

    private func buildMenu(target: MenuBarRunnerMenuTarget) -> NSMenu {
        let menu = NSMenu()
        let openItem = NSMenuItem(title: "打开主窗口", action: #selector(MenuBarRunnerMenuTarget.openMainWindow), keyEquivalent: "")
        openItem.target = target
        menu.addItem(openItem)
        let keepAwakeItem = NSMenuItem(title: "切换保持常亮", action: #selector(MenuBarRunnerMenuTarget.toggleKeepAwake), keyEquivalent: "")
        keepAwakeItem.target = target
        menu.addItem(keepAwakeItem)
        let cleanItem = NSMenuItem(title: "清洁屏幕…", action: #selector(MenuBarRunnerMenuTarget.startCleanScreen), keyEquivalent: "")
        cleanItem.target = target
        menu.addItem(cleanItem)
        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "退出资源管理", action: #selector(MenuBarRunnerMenuTarget.quitApplication), keyEquivalent: "q")
        quitItem.target = target
        menu.addItem(quitItem)
        return menu
    }

    private func makeFrame(index: Int) -> NSImage {
        let base = NSImage(
            systemSymbolName: style.symbolName,
            accessibilityDescription: style.title
        ) ?? NSImage(size: NSSize(width: 18, height: 18))
        let configured = base.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        ) ?? base
        let symbolSize = configured.size
        let canvas = NSSize(
            width: max(22, symbolSize.width + 4),
            height: max(20, symbolSize.height + 2)
        )
        let image = NSImage(size: canvas)
        image.lockFocus()
        if let context = NSGraphicsContext.current?.cgContext {
            if direction == .left {
                context.translateBy(x: canvas.width, y: 0)
                context.scaleBy(x: -1, y: 1)
            }
        }
        let bob: CGFloat = index == 0 ? 0 : 1
        let drift: CGFloat = index == 0 ? 0 : (direction == .right ? 1 : -1)
        let drawRect = NSRect(
            x: (canvas.width - symbolSize.width) / 2 + drift + (direction == .left ? -2 * drift : 0),
            y: (canvas.height - symbolSize.height) / 2 + bob,
            width: symbolSize.width,
            height: symbolSize.height
        )
        configured.draw(in: drawRect)
        image.unlockFocus()
        image.isTemplate = true
        return image
    }

    private func refreshImageIfInstalled() {
        guard isEnabled, installed else { return }
        presenter.updateImage(makeFrame(index: frameIndex))
        if isEffectivelyStatic {
            frameIndex = 0
            presenter.updateImage(makeFrame(index: 0))
        }
    }

    private func startTimerIfNeeded() {
        guard startTimerOnEnable else { return }
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick(now: ProcessInfo.processInfo.systemUptime)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func persist() {
        defaults.set(style.rawValue, forKey: Self.styleKey)
        defaults.set(direction.rawValue, forKey: Self.directionKey)
        defaults.set(animationMode.rawValue, forKey: Self.animationKey)
    }
}

@MainActor
private final class MenuBarRunnerMenuTarget: NSObject {
    var onOpenMainWindow: (() -> Void)?
    var onToggleKeepAwake: (() -> Void)?
    var onStartCleanScreen: (() -> Void)?
    var onQuit: (() -> Void)?

    @objc func openMainWindow() { onOpenMainWindow?() }
    @objc func toggleKeepAwake() { onToggleKeepAwake?() }
    @objc func startCleanScreen() { onStartCleanScreen?() }
    @objc func quitApplication() { onQuit?() }
}

/// 真实后端：NSStatusItem、系统 CPU 负载、空闲时间与减弱动态效果。
@MainActor
final class SystemMenuBarRunnerPresenter: MenuBarRunnerPresenting {
    private var statusItem: NSStatusItem?
    private var previousTicks: [UInt32]?

    var reduceMotionEnabled: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    var cpuLoad: Double {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return 0 }
        let ticks: [UInt32] = withUnsafePointer(to: &info.cpu_ticks) {
            $0.withMemoryRebound(to: UInt32.self, capacity: 4) {
                Array(UnsafeBufferPointer(start: $0, count: 4))
            }
        }
        defer { previousTicks = ticks }
        guard let previous = previousTicks, previous.count == 4 else { return 0 }
        let deltas = zip(ticks, previous).map { Double($0 &- $1) }
        let total = deltas.reduce(0, +)
        guard total > 0 else { return 0 }
        let busy = deltas[0] + deltas[1] + deltas[3]
        return min(max(busy / total, 0), 1)
    }

    var idleSeconds: TimeInterval {
        let mouse = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .mouseMoved)
        let key = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        let scroll = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .scrollWheel)
        return max(mouse, max(key, scroll))
    }

    func installStatusItem(image: NSImage, menu: NSMenu) -> Bool {
        uninstallStatusItem()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = image
        item.button?.imagePosition = .imageOnly
        item.button?.toolTip = "资源管理"
        item.menu = menu
        statusItem = item
        return true
    }

    func updateImage(_ image: NSImage) {
        statusItem?.button?.image = image
    }

    func uninstallStatusItem() {
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
        }
        statusItem = nil
    }

    func openMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: {
            $0.canBecomeMain && $0.styleMask.contains(.titled)
        }) {
            window.makeKeyAndOrderFront(nil)
        }
    }
}
