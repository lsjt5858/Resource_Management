import AppKit
import Combine
import Foundation

enum MenuBarStatusContent: String, CaseIterable, Identifiable, Equatable, Sendable {
    case iconOnly
    case iconAndCPU

    var id: String { rawValue }
    var title: String { self == .iconOnly ? "仅图标" : "图标与 CPU" }
}

@MainActor
protocol MenuBarStatusSampling: AnyObject {
    func sampleCPU() -> Double?
}

@MainActor
final class SystemMenuBarStatusSampler: MenuBarStatusSampling {
    private var previousTicks: [UInt32]?

    func sampleCPU() -> Double? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        let ticks: [UInt32] = withUnsafePointer(to: &info.cpu_ticks) {
            $0.withMemoryRebound(to: UInt32.self, capacity: 4) {
                Array(UnsafeBufferPointer(start: $0, count: 4))
            }
        }
        defer { previousTicks = ticks }
        guard let previous = previousTicks, previous.count == 4 else { return nil }
        let deltas = zip(ticks, previous).map { Double($0 &- $1) }
        let total = deltas.reduce(0, +)
        guard total > 0 else { return nil }
        let busy = deltas[0] + deltas[1] + deltas[3]
        return min(max(busy / total, 0), 1) * 100
    }
}

@MainActor
protocol MenuBarStatusPresenting: AnyObject {
    func installStatusItem(title: String, target: AnyObject, action: Selector, menu: NSMenu) -> Bool
    func updateTitle(_ title: String)
    func uninstallStatusItem()
    func showMenu()
    func openMainWindow()
    func openMenuPanel()
}

@MainActor
final class SystemMenuBarStatusPresenter: MenuBarStatusPresenting {
    private var statusItem: NSStatusItem?
    private var menu: NSMenu?

    func installStatusItem(title: String, target: AnyObject, action: Selector, menu: NSMenu) -> Bool {
        uninstallStatusItem()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = item.button else {
            NSStatusBar.system.removeStatusItem(item)
            return false
        }
        button.image = NSImage(systemSymbolName: "gauge.with.dots.needle.50percent", accessibilityDescription: "资源管理")
        button.image?.isTemplate = true
        button.imagePosition = .imageLeft
        button.title = title
        button.setAccessibilityLabel("资源管理菜单栏")
        button.target = target
        button.action = action
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        self.menu = menu
        statusItem = item
        return true
    }

    func updateTitle(_ title: String) {
        statusItem?.button?.title = title
    }

    func uninstallStatusItem() {
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
        }
        statusItem = nil
        menu = nil
    }

    func showMenu() {
        guard let statusItem, let button = statusItem.button, let menu else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    func openMainWindow() {
        DashboardWindowRouter.shared.show(panel: false)
    }

    func openMenuPanel() {
        DashboardWindowRouter.shared.show(panel: true)
    }
}

@MainActor
private final class MenuBarStatusTarget: NSObject {
    var onClick: ((Bool) -> Void)?
    var onOpenMainWindow: (() -> Void)?
    var onOpenMenuPanel: (() -> Void)?
    var onToggleKeepAwake: (() -> Void)?
    var onStartCleanScreen: (() -> Void)?
    var onQuit: (() -> Void)?

    @objc func statusItemClicked(_ sender: Any?) {
        onClick?(NSApp.currentEvent?.type == .rightMouseUp)
    }
    @objc func openMainWindow() { onOpenMainWindow?() }
    @objc func openMenuPanel() { onOpenMenuPanel?() }
    @objc func toggleKeepAwake() { onToggleKeepAwake?() }
    @objc func startCleanScreen() { onStartCleanScreen?() }
    @objc func quitApplication() { onQuit?() }
}

/// F181 · 系统菜单栏驻留与状态面板控制器。
///
/// 默认关闭并持久化；开启后创建真实 NSStatusItem，按设置显示图标或 CPU，
/// 左键打开应用内状态面板、右键打开快捷菜单（可交换）；菜单提供打开主窗口、
/// 状态面板、保持常亮、清洁屏幕与退出。
@MainActor
final class MenuBarStatusController: ObservableObject {
    static let shared = MenuBarStatusController()

    @Published private(set) var isEnabled = false
    @Published private(set) var lastError: String?
    @Published private(set) var lastTitle = ""
    @Published private(set) var lastCPUPercent: Double?
    @Published var displayContent: MenuBarStatusContent {
        didSet {
            guard oldValue != displayContent else { return }
            defaults.set(displayContent.rawValue, forKey: Self.contentKey)
            updateTitleIfEnabled()
        }
    }
    @Published var swapClickActions: Bool {
        didSet {
            guard oldValue != swapClickActions else { return }
            defaults.set(swapClickActions, forKey: Self.swapKey)
        }
    }

    private let presenter: MenuBarStatusPresenting
    private let sampler: MenuBarStatusSampling
    private let defaults: UserDefaults
    private let autoTicking: Bool
    private var target: MenuBarStatusTarget?
    private var timer: Timer?
    private static let enabledKey = "menuBarStatus.enabled"
    private static let contentKey = "menuBarStatus.content"
    private static let swapKey = "menuBarStatus.swapClicks"

    init(
        presenter: MenuBarStatusPresenting = SystemMenuBarStatusPresenter(),
        sampler: MenuBarStatusSampling = SystemMenuBarStatusSampler(),
        defaults: UserDefaults = .standard,
        autoTicking: Bool = true,
        registerOnInit: Bool = true
    ) {
        self.presenter = presenter
        self.sampler = sampler
        self.defaults = defaults
        self.autoTicking = autoTicking
        self.displayContent = MenuBarStatusContent(rawValue: defaults.string(forKey: Self.contentKey) ?? "") ?? .iconOnly
        self.swapClickActions = defaults.bool(forKey: Self.swapKey)
        if registerOnInit && defaults.bool(forKey: Self.enabledKey) {
            _ = enable(persist: false)
        }
    }

    @discardableResult
    func enable() -> Bool {
        enable(persist: true)
    }

    func disable() {
        stopTimer()
        presenter.uninstallStatusItem()
        isEnabled = false
        target = nil
        lastError = nil
        defaults.set(false, forKey: Self.enabledKey)
    }

    func tick() {
        guard isEnabled else { return }
        let cpu = sampler.sampleCPU()
        lastCPUPercent = cpu
        let title = titleText(cpu: cpu)
        lastTitle = title
        presenter.updateTitle(title)
    }

    func handleClick(isRightClick: Bool) {
        guard isEnabled else { return }
        if isRightClick != swapClickActions {
            presenter.showMenu()
        } else {
            presenter.openMenuPanel()
        }
    }

    func openMenuPanel() {
        presenter.openMenuPanel()
    }

    private func enable(persist: Bool) -> Bool {
        if isEnabled { return true }
        let target = MenuBarStatusTarget()
        target.onClick = { [weak self] right in self?.handleClick(isRightClick: right) }
        target.onOpenMainWindow = { [weak self] in self?.presenter.openMainWindow() }
        target.onOpenMenuPanel = { [weak self] in self?.presenter.openMenuPanel() }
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
        target.onQuit = { NSApp.terminate(nil) }
        let menu = buildMenu(target: target)
        let title = titleText(cpu: nil)
        guard presenter.installStatusItem(
            title: title,
            target: target,
            action: #selector(MenuBarStatusTarget.statusItemClicked(_:)),
            menu: menu
        ) else {
            lastError = "无法在菜单栏显示状态项，请稍后重试。"
            return false
        }
        self.target = target
        isEnabled = true
        lastTitle = title
        lastError = nil
        if persist { defaults.set(true, forKey: Self.enabledKey) }
        startTimerIfNeeded()
        return true
    }

    private func buildMenu(target: MenuBarStatusTarget) -> NSMenu {
        let menu = NSMenu()
        let openMain = NSMenuItem(title: "打开主窗口", action: #selector(MenuBarStatusTarget.openMainWindow), keyEquivalent: "")
        openMain.target = target
        menu.addItem(openMain)
        let openPanel = NSMenuItem(title: "打开状态面板", action: #selector(MenuBarStatusTarget.openMenuPanel), keyEquivalent: "")
        openPanel.target = target
        menu.addItem(openPanel)
        menu.addItem(.separator())
        let keepAwake = NSMenuItem(title: "切换保持常亮", action: #selector(MenuBarStatusTarget.toggleKeepAwake), keyEquivalent: "")
        keepAwake.target = target
        menu.addItem(keepAwake)
        let clean = NSMenuItem(title: "清洁屏幕…", action: #selector(MenuBarStatusTarget.startCleanScreen), keyEquivalent: "")
        clean.target = target
        menu.addItem(clean)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出资源管理", action: #selector(MenuBarStatusTarget.quitApplication), keyEquivalent: "q")
        quit.target = target
        menu.addItem(quit)
        return menu
    }

    private func titleText(cpu: Double?) -> String {
        switch displayContent {
        case .iconOnly: return ""
        case .iconAndCPU:
            guard let cpu else { return "CPU —" }
            return "CPU \(Int(cpu.rounded()))%"
        }
    }

    private func updateTitleIfEnabled() {
        guard isEnabled else { return }
        let title = titleText(cpu: lastCPUPercent)
        lastTitle = title
        presenter.updateTitle(title)
    }

    private func startTimerIfNeeded() {
        guard autoTicking else { return }
        timer?.invalidate()
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}
