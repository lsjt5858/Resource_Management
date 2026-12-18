import AppKit
import Carbon
import Combine
import Foundation
import ResourceCore

extension Notification.Name {
    static let moleOpenMenuPanel = Notification.Name("mole.open.menuPanel")
}

/// F072 · 全局快捷键真实控制器。
///
/// - 使用 Carbon `RegisterEventHotKey` 注册系统级快捷键，不依赖辅助功能权限；
/// - 配置持久化在 `UserDefaults`；冲突组合允许保留在列表中但冲突动作不注册并提示处理；
/// - 动作执行真实接入：保持常亮、清洁屏幕、隐藏桌面、主窗口、菜单栏面板；
/// - 风扇降温与外接显示器动作尚未接入，对应快捷键拒绝设置。
@MainActor
final class GlobalShortcutController: ObservableObject {
    static let shared = GlobalShortcutController()

    static let supportedActions: Set<GlobalShortcutAction> = [
        .mainWindow, .menuPanel, .keepAwake, .cleanScreen, .hideDesktop
    ]
    private static let storageKey = "globalShortcuts.v1"
    private static let hotKeySignature: OSType = 0x4D4F4C45 // 'MOLE'

    @Published private(set) var configuration: ShortcutConfiguration
    @Published private(set) var lastError: String?

    private let defaults: UserDefaults
    private let registerSystemHotKeys: Bool
    private let actionHandler: ((GlobalShortcutAction) -> Void)?
    private var hotKeyRefs: [GlobalShortcutAction: EventHotKeyRef] = [:]
    private var handlerRef: EventHandlerRef?

    init(
        defaults: UserDefaults = .standard,
        registerSystemHotKeys: Bool = true,
        actionHandler: ((GlobalShortcutAction) -> Void)? = nil
    ) {
        self.defaults = defaults
        self.registerSystemHotKeys = registerSystemHotKeys
        self.actionHandler = actionHandler
        configuration = Self.load(from: defaults)
        if registerSystemHotKeys {
            applyHotKeyRegistration()
        }
    }

    func isSupported(_ action: GlobalShortcutAction) -> Bool {
        Self.supportedActions.contains(action)
    }

    @discardableResult
    func setShortcut(_ shortcut: GlobalShortcut?, for action: GlobalShortcutAction) -> Bool {
        guard isSupported(action) else { return false }
        var next = configuration
        next.set(shortcut, for: action)
        return commit(next)
    }

    @discardableResult
    func clear(_ action: GlobalShortcutAction) -> Bool {
        guard isSupported(action) else { return false }
        var next = configuration
        next.clear(action)
        return commit(next)
    }

    @discardableResult
    func resetAll() -> Bool {
        var next = configuration
        next.resetAll()
        return commit(next)
    }

    /// 保留指定动作的组合，清除其他冲突动作并重新注册；返回被清除的动作。
    @discardableResult
    func resolveConflict(for action: GlobalShortcutAction) -> [GlobalShortcutAction] {
        guard let shortcut = configuration.binding(for: action) else { return [] }
        var next = configuration
        let cleared = next.resolveConflict(for: shortcut, keeping: action)
        guard !cleared.isEmpty else { return [] }
        _ = commit(next)
        return cleared
    }

    /// 触发快捷键动作；Carbon 回调与测试都走这里。
    func perform(_ action: GlobalShortcutAction) {
        guard isSupported(action) else { return }
        if let actionHandler {
            actionHandler(action)
            return
        }
        switch action {
        case .mainWindow:
            NSApp.activate(ignoringOtherApps: true)
            if let window = NSApp.windows.first(where: { $0.canBecomeMain && $0.styleMask.contains(.titled) }) {
                window.makeKeyAndOrderFront(nil)
            }
        case .menuPanel:
            NSApp.activate(ignoringOtherApps: true)
            NotificationCenter.default.post(name: .moleOpenMenuPanel, object: nil)
        case .keepAwake:
            let keepAwake = KeepAwakeController.shared
            if keepAwake.state.isActive {
                keepAwake.stop()
            } else {
                _ = keepAwake.start(target: .both, duration: .continuous)
            }
        case .cleanScreen:
            let cleanScreen = CleanScreenController.shared
            if cleanScreen.state.isActive {
                cleanScreen.exit()
            } else {
                _ = cleanScreen.start(durationSeconds: nil)
            }
        case .hideDesktop:
            let desktop = DesktopVisibilityController.shared
            if desktop.isHidden {
                _ = desktop.restore()
            } else {
                _ = desktop.hide()
            }
        case .fanCooling, .externalDisplay:
            break
        }
    }

    // MARK: - Persistence

    static func encode(_ shortcut: GlobalShortcut) -> String {
        let modifiers = shortcut.modifiers.map(\.rawValue).sorted().joined(separator: ",")
        return modifiers + "|" + shortcut.key
    }

    static func decode(_ raw: String) -> GlobalShortcut? {
        let parts = raw.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let modifiers = parts[0].split(separator: ",").compactMap {
            GlobalShortcut.Modifier(rawValue: String($0))
        }
        guard !modifiers.isEmpty else { return nil }
        return GlobalShortcut(modifiers: Set(modifiers), key: String(parts[1]))
    }

    static func load(from defaults: UserDefaults) -> ShortcutConfiguration {
        var bindings: [GlobalShortcutAction: GlobalShortcut] = [:]
        if let raw = defaults.dictionary(forKey: storageKey) as? [String: String] {
            for action in GlobalShortcutAction.allCases {
                guard let encoded = raw[action.rawValue],
                      let shortcut = decode(encoded) else { continue }
                bindings[action] = shortcut
            }
        }
        return ShortcutConfiguration(defaults: [:], bindings: bindings)
    }

    static func save(_ configuration: ShortcutConfiguration, to defaults: UserDefaults) {
        var raw: [String: String] = [:]
        for action in GlobalShortcutAction.allCases {
            if let shortcut = configuration.binding(for: action) {
                raw[action.rawValue] = encode(shortcut)
            }
        }
        if raw.isEmpty {
            defaults.removeObject(forKey: storageKey)
        } else {
            defaults.set(raw, forKey: storageKey)
        }
    }

    private func commit(_ next: ShortcutConfiguration) -> Bool {
        configuration = next
        Self.save(next, to: defaults)
        if registerSystemHotKeys {
            applyHotKeyRegistration()
        } else {
            lastError = next.hasConflicts
                ? "存在快捷键冲突：冲突动作未注册，请先清除其他冲突。"
                : nil
        }
        return true
    }

    // MARK: - Carbon registration

    private func applyHotKeyRegistration() {
        unregisterAllHotKeys()
        lastError = nil
        let conflicts = configuration.conflicts
        if !conflicts.isEmpty {
            lastError = "存在快捷键冲突：冲突动作未注册，请先清除其他冲突。"
        }
        guard installHandlerIfNeeded() else {
            lastError = "无法安装全局快捷键事件处理器。"
            return
        }
        let conflictingActions = Set(conflicts.values.flatMap { $0 })
        for action in GlobalShortcutAction.allCases where Self.supportedActions.contains(action) {
            guard !conflictingActions.contains(action),
                  let shortcut = configuration.binding(for: action) else { continue }
            guard let keyCode = GlobalShortcutKeyMap.virtualKeyCode(for: shortcut.key) else {
                lastError = "快捷键 \(shortcut.display) 的键名不受支持。"
                continue
            }
            var ref: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(
                signature: Self.hotKeySignature,
                id: Self.hotKeyID(for: action)
            )
            let status = RegisterEventHotKey(
                keyCode,
                GlobalShortcutKeyMap.carbonModifiers(shortcut.modifiers),
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if status == noErr, let ref {
                hotKeyRefs[action] = ref
            } else {
                lastError = "无法注册快捷键 \(shortcut.display)（可能已被系统占用）。"
            }
        }
    }

    private func unregisterAllHotKeys() {
        for ref in hotKeyRefs.values {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
    }

    private func installHandlerIfNeeded() -> Bool {
        if handlerRef != nil { return true }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let callback: EventHandlerUPP = { _, event, userData in
            guard let event, let userData else { return noErr }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr else { return noErr }
            let controller = Unmanaged<GlobalShortcutController>
                .fromOpaque(userData)
                .takeUnretainedValue()
            let id = hotKeyID.id
            MainActor.assumeIsolated {
                controller.handleHotKey(id: id)
            }
            return noErr
        }
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventType,
            userData,
            &handlerRef
        )
        return status == noErr
    }

    private func handleHotKey(id: UInt32) {
        guard let action = Self.action(forHotKeyID: id) else { return }
        perform(action)
    }

    private static func hotKeyID(for action: GlobalShortcutAction) -> UInt32 {
        UInt32((GlobalShortcutAction.allCases.firstIndex(of: action) ?? 0) + 1)
    }

    private static func action(forHotKeyID id: UInt32) -> GlobalShortcutAction? {
        let index = Int(id) - 1
        guard GlobalShortcutAction.allCases.indices.contains(index) else { return nil }
        return GlobalShortcutAction.allCases[index]
    }
}
