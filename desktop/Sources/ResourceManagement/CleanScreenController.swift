import AppKit
import ApplicationServices
import Combine
import Foundation
import ResourceCore

@MainActor
protocol CleanScreenOverlayPresenting: AnyObject {
    func showOverlay(hint: String, onExit: @escaping () -> Void) -> Bool
    func hideOverlay()
}

@MainActor
protocol CleanScreenKeyBlocking: AnyObject {
    func startBlockingSpecialKeys() -> Bool
    func stopBlockingSpecialKeys()
}

/// F060 · 清洁屏幕真实控制器：黑屏覆盖窗口、Esc/按钮/定时退出、光标隐藏与特殊键拦截。
@MainActor
final class CleanScreenController: ObservableObject {
    static let shared = CleanScreenController()

    @Published private(set) var state: CleanScreenSession.State
    @Published private(set) var isBlockingSpecialKeys = false
    @Published private(set) var lastError: String?

    private let presenter: CleanScreenOverlayPresenting
    private let keyBlocker: CleanScreenKeyBlocking
    private let accessibilityTrusted: () -> Bool
    private let autoTicking: Bool
    private var tickTask: Task<Void, Never>?
    private var overlayShown = false

    init(
        presenter: CleanScreenOverlayPresenting = AppKitCleanScreenOverlayPresenter(),
        keyBlocker: CleanScreenKeyBlocking = CGEventCleanScreenKeyBlocker(),
        accessibilityTrusted: @escaping () -> Bool = { AXIsProcessTrusted() },
        autoTicking: Bool = true
    ) {
        self.presenter = presenter
        self.keyBlocker = keyBlocker
        self.accessibilityTrusted = accessibilityTrusted
        self.autoTicking = autoTicking
        state = CleanScreenSession.State(
            permission: accessibilityTrusted() ? .granted : .denied
        )
    }

    /// 刷新辅助功能权限并在会话中同步拦截状态。
    func refreshPermission() {
        let permission: CleanScreenSession.Permission = accessibilityTrusted() ? .granted : .denied
        state.setPermission(permission)
        guard state.isActive else { return }
        if permission == .granted {
            if !isBlockingSpecialKeys {
                if keyBlocker.startBlockingSpecialKeys() {
                    isBlockingSpecialKeys = true
                } else {
                    lastError = "无法启动特殊键拦截；黑屏清洁仍可正常使用。"
                }
            }
        } else if isBlockingSpecialKeys {
            keyBlocker.stopBlockingSpecialKeys()
            isBlockingSpecialKeys = false
        }
    }

    @discardableResult
    func start(durationSeconds: Int? = nil, now: Date = Date()) -> Bool {
        refreshPermission()
        let hint: String
        if let durationSeconds {
            hint = "清洁屏幕中：\(Self.durationText(durationSeconds))后自动退出；按 Esc 或点击按钮可提前退出"
        } else {
            hint = "清洁屏幕中：按 Esc 或点击「退出清洁屏幕」按钮退出"
        }
        guard state.start(durationSeconds: durationSeconds, now: now) else { return false }
        guard presenter.showOverlay(hint: hint, onExit: { [weak self] in
            self?.exit()
        }) else {
            _ = state.exitManually()
            lastError = "无法创建清洁屏幕覆盖窗口。"
            return false
        }
        overlayShown = true
        lastError = nil
        if state.permission == .granted {
            if keyBlocker.startBlockingSpecialKeys() {
                isBlockingSpecialKeys = true
            } else {
                lastError = "无法启动特殊键拦截；黑屏清洁仍可正常使用。"
            }
        }
        if autoTicking { startTicking() }
        return true
    }

    func exit() {
        tickTask?.cancel()
        tickTask = nil
        _ = state.exitManually()
        cleanupOverlay()
        lastError = nil
    }

    func tick(now: Date = Date()) {
        guard state.tick(now: now) == .timer else { return }
        tickTask?.cancel()
        tickTask = nil
        cleanupOverlay()
    }

    private func cleanupOverlay() {
        if isBlockingSpecialKeys {
            keyBlocker.stopBlockingSpecialKeys()
            isBlockingSpecialKeys = false
        }
        if overlayShown {
            presenter.hideOverlay()
            overlayShown = false
        }
    }

    private func startTicking() {
        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self else { return }
                self.tick()
            }
        }
    }

    private static func durationText(_ seconds: Int) -> String {
        if seconds % 60 == 0 { return "\(seconds / 60) 分钟" }
        return "\(seconds) 秒"
    }
}

/// 真实黑屏覆盖：在每块屏幕创建置顶无边框窗口，隐藏光标，Esc/按钮退出。
@MainActor
final class AppKitCleanScreenOverlayPresenter: CleanScreenOverlayPresenting {
    private var windows: [CleanScreenWindow] = []
    private var cursorHidden = false

    func showOverlay(hint: String, onExit: @escaping () -> Void) -> Bool {
        guard !NSScreen.screens.isEmpty else { return false }
        hideOverlay()
        var created: [CleanScreenWindow] = []
        for screen in NSScreen.screens {
            let window = CleanScreenWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.setFrame(screen.frame, display: true)
            window.level = .screenSaver
            window.backgroundColor = .black
            window.isOpaque = true
            window.hasShadow = false
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            let view = CleanScreenOverlayView(
                frame: NSRect(origin: .zero, size: screen.frame.size),
                hint: hint,
                onExit: onExit
            )
            window.contentView = view
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(view)
            created.append(window)
        }
        windows = created
        NSApp.activate(ignoringOtherApps: true)
        if let keyWindow = created.first(where: { $0.isKeyWindow }) ?? created.first,
           let view = keyWindow.contentView {
            keyWindow.makeFirstResponder(view)
        }
        if !cursorHidden {
            NSCursor.hide()
            cursorHidden = true
        }
        return true
    }

    func hideOverlay() {
        for window in windows {
            window.orderOut(nil)
            window.contentView = nil
        }
        windows.removeAll()
        if cursorHidden {
            NSCursor.unhide()
            cursorHidden = false
        }
    }
}

private final class CleanScreenWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private final class CleanScreenOverlayView: NSView {
    private let onExit: () -> Void
    private let exitButton: NSButton

    override var acceptsFirstResponder: Bool { true }

    init(frame: NSRect, hint: String, onExit: @escaping () -> Void) {
        self.onExit = onExit
        exitButton = NSButton(title: "退出清洁屏幕", target: nil, action: nil)
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor

        let label = NSTextField(labelWithString: hint)
        label.textColor = NSColor(calibratedWhite: 0.6, alpha: 1)
        label.font = .systemFont(ofSize: 17, weight: .medium)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        exitButton.bezelStyle = .rounded
        exitButton.target = self
        exitButton.action = #selector(exitPressed)
        exitButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(exitButton)

        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 48),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
            exitButton.centerXAnchor.constraint(equalTo: centerXAnchor),
            exitButton.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        dirtyRect.fill()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onExit()
            return
        }
        // 清洁屏幕期间吞掉普通按键，避免误触底层页面。
    }

    override func mouseDown(with event: NSEvent) {
        // 点击空白黑屏不退出，避免擦拭时误触；仅按钮与 Esc 退出。
    }

    @objc private func exitPressed() {
        onExit()
    }
}

/// 辅助功能已授权时通过会话级事件 Tap 拦截亮度、音量与媒体特殊键；未授权则不拦截。
@MainActor
final class CGEventCleanScreenKeyBlocker: CleanScreenKeyBlocking {
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    func startBlockingSpecialKeys() -> Bool {
        guard eventTap == nil else { return true }
        guard AXIsProcessTrusted() else { return false }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: cleanScreenEventTapCallback,
            userInfo: nil
        ) else { return false }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        runLoopSource = source
        return true
    }

    func stopBlockingSpecialKeys() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
    }
}

/// 亮度、音量、静音与媒体播放等系统特殊键码。
private let cleanScreenBlockedKeyCodes: Set<Int64> = [
    16, 17, 18, 72, 73, 74, 81, 107, 144, 145
]

private let cleanScreenEventTapCallback: CGEventTapCallBack = { _, type, event, _ in
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        return Unmanaged.passUnretained(event)
    }
    if type == .keyDown {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        if cleanScreenBlockedKeyCodes.contains(keyCode) {
            return nil
        }
    }
    return Unmanaged.passUnretained(event)
}
