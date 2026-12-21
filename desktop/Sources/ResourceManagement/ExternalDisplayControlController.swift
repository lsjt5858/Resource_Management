import ApplicationServices
import AppKit
import Combine
import CoreGraphics
import Foundation

enum ExternalDisplayKey: Equatable, Sendable {
    case brightnessUp
    case brightnessDown
    case volumeUp
    case volumeDown
    case mute
}

struct ExternalDisplayInfo: Identifiable, Equatable, Sendable {
    let id: UInt32
    let name: String
    let isBuiltin: Bool
}

@MainActor
protocol ExternalDisplayControlBackend: AnyObject {
    func accessibilityTrusted() -> Bool
    func requestAccessibilityPrompt()
    func startIntercepting(handler: @escaping (ExternalDisplayKey) -> Bool) -> Bool
    func stopIntercepting()
    func displays() -> [ExternalDisplayInfo]
    func pointerDisplayID() -> UInt32?
    func currentBrightness(displayID: UInt32) -> Double?
    func setBrightness(_ value: Double, displayID: UInt32) -> Bool
    func currentVolume() -> Double?
    func setVolume(_ value: Double) -> Bool
    func toggleMute() -> Bool
}

private final class ExternalDisplayHandlerBox {
    let handler: (ExternalDisplayKey) -> Bool

    init(handler: @escaping (ExternalDisplayKey) -> Bool) {
        self.handler = handler
    }
}

@MainActor
final class ProcessExternalDisplayControlBackend: ExternalDisplayControlBackend {
    typealias Runner = (_ executable: String, _ arguments: [String]) -> (status: Int32, stdout: String, stderr: String)?

    private let helperPath: String
    private let runner: Runner
    private let fileManager = FileManager.default
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var handlerBox: ExternalDisplayHandlerBox?

    init(
        helperPath: URL? = nil,
        runner: @escaping Runner = ProcessExternalDisplayControlBackend.defaultRunner
    ) {
        if let helperPath {
            self.helperPath = helperPath.path
        } else {
            self.helperPath = ProcessExternalDisplayControlBackend.defaultHelperPath()
        }
        self.runner = runner
    }

    func accessibilityTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    func requestAccessibilityPrompt() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    func startIntercepting(handler: @escaping (ExternalDisplayKey) -> Bool) -> Bool {
        stopIntercepting()
        let box = ExternalDisplayHandlerBox(handler: handler)
        let mask = CGEventMask(1 << 14)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard type.rawValue == 14, let userInfo else {
                    return Unmanaged.passUnretained(event)
                }
                let box = Unmanaged<ExternalDisplayHandlerBox>.fromOpaque(userInfo).takeUnretainedValue()
                guard let nsEvent = NSEvent(cgEvent: event) else {
                    return Unmanaged.passUnretained(event)
                }
                let data1 = nsEvent.data1
                let keyCode = (data1 & 0xFFFF0000) >> 16
                let keyFlags = data1 & 0x0000FFFF
                guard (keyFlags & 0xFF00) == 0x0A00 else {
                    return Unmanaged.passUnretained(event)
                }
                let key: ExternalDisplayKey
                switch keyCode {
                case 2: key = .brightnessUp
                case 3: key = .brightnessDown
                case 0: key = .volumeUp
                case 1: key = .volumeDown
                case 7: key = .mute
                default: return Unmanaged.passUnretained(event)
                }
                let consumed = MainActor.assumeIsolated { box.handler(key) }
                return consumed ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(box).toOpaque()
        ) else {
            return false
        }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        runLoopSource = source
        handlerBox = box
        return true
    }

    func stopIntercepting() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        runLoopSource = nil
        eventTap = nil
        handlerBox = nil
    }

    func displays() -> [ExternalDisplayInfo] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        var externalIndex = 0
        return ids.prefix(Int(count)).map { id in
            let builtin = CGDisplayIsBuiltin(id) != 0
            let name: String
            if builtin {
                name = "内建显示器"
            } else {
                externalIndex += 1
                name = "外接显示器 \(externalIndex)"
            }
            return ExternalDisplayInfo(id: id, name: name, isBuiltin: builtin)
        }
    }

    func pointerDisplayID() -> UInt32? {
        let point = NSEvent.mouseLocation
        for screen in NSScreen.screens where screen.frame.contains(point) {
            if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                return number.uint32Value
            }
        }
        return nil
    }

    func currentBrightness(displayID: UInt32) -> Double? {
        guard isHelperAvailable,
              let result = runner(helperPath, ["display-brightness-get", String(displayID)]),
              result.status == 0,
              let value = Double(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        return min(max(value, 0), 1)
    }

    func setBrightness(_ value: Double, displayID: UInt32) -> Bool {
        guard isHelperAvailable else { return false }
        let clamped = min(max(value, 0), 1)
        guard let result = runner(helperPath, ["display-brightness-set", String(displayID), String(format: "%.4f", clamped)]),
              result.status == 0 else { return false }
        return true
    }

    func currentVolume() -> Double? {
        guard isHelperAvailable,
              let result = runner(helperPath, ["display-volume-get"]),
              result.status == 0,
              let value = Double(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        return min(max(value, 0), 1)
    }

    func setVolume(_ value: Double) -> Bool {
        guard isHelperAvailable else { return false }
        let clamped = min(max(value, 0), 1)
        guard let result = runner(helperPath, ["display-volume-set", String(format: "%.4f", clamped)]),
              result.status == 0 else { return false }
        return true
    }

    func toggleMute() -> Bool {
        guard isHelperAvailable,
              let result = runner(helperPath, ["display-mute-toggle"]),
              result.status == 0 else { return false }
        return true
    }

    private var isHelperAvailable: Bool {
        fileManager.isExecutableFile(atPath: helperPath)
    }

    nonisolated private static func defaultHelperPath() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            "/usr/local/libexec/mole-hardware-helper",
            home.appendingPathComponent("Library/Application Support/ResourceManagement/Helper/mole-hardware-helper").path
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? candidates[0]
    }

    nonisolated private static func defaultRunner(_ executable: String, _ arguments: [String]) -> (status: Int32, stdout: String, stderr: String)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        do {
            try process.run()
        } catch {
            return nil
        }
        process.waitUntilExit()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        return (
            process.terminationStatus,
            String(data: outData, encoding: .utf8) ?? "",
            String(data: errData, encoding: .utf8) ?? ""
        )
    }
}

/// F065 · 外屏硬件亮度与音量媒体键控制器。
///
/// 默认关闭并持久化；开启前检查辅助功能权限并安装系统定义媒体键监听；
/// 按指针所在屏幕调节兼容外接显示器亮度，HDMI/DisplayPort 音频输出可调音量与静音；
/// 通过固定硬件助手协议控制，未安装助手或当前屏幕不支持时不消费按键并提示。
@MainActor
final class ExternalDisplayControlController: ObservableObject {
    static let shared = ExternalDisplayControlController()

    @Published private(set) var isEnabled = false
    @Published private(set) var notice: String?
    @Published private(set) var lastError: String?
    @Published private(set) var pointerDisplay: ExternalDisplayInfo?

    private let backend: ExternalDisplayControlBackend
    private let defaults: UserDefaults
    private let registerOnInit: Bool
    private static let storageKey = "externalDisplayControl.enabled"
    private static let step = 0.0625

    init(
        backend: ExternalDisplayControlBackend = ProcessExternalDisplayControlBackend(),
        defaults: UserDefaults = .standard,
        registerOnInit: Bool = true
    ) {
        self.backend = backend
        self.defaults = defaults
        self.registerOnInit = registerOnInit
        let stored = defaults.bool(forKey: Self.storageKey)
        if stored && registerOnInit {
            _ = startMonitoring(persist: false)
        } else {
            isEnabled = false
        }
    }

    @discardableResult
    func enable() -> Bool {
        startMonitoring(persist: true)
    }

    func disable() {
        backend.stopIntercepting()
        isEnabled = false
        defaults.set(false, forKey: Self.storageKey)
        notice = nil
        lastError = nil
    }

    func refreshPointerDisplay() {
        let displays = backend.displays()
        if let id = backend.pointerDisplayID(), let display = displays.first(where: { $0.id == id }) {
            pointerDisplay = display
        } else {
            pointerDisplay = nil
        }
    }

    func handleKey(_ key: ExternalDisplayKey) -> Bool {
        guard isEnabled else { return false }
        let displays = backend.displays()
        guard let pointerID = backend.pointerDisplayID(),
              let display = displays.first(where: { $0.id == pointerID }) else {
            notice = "指针所在位置没有可用显示器。"
            return false
        }
        pointerDisplay = display
        switch key {
        case .brightnessUp, .brightnessDown:
            guard let current = backend.currentBrightness(displayID: display.id) else {
                notice = "当前显示器不支持硬件亮度控制。"
                return false
            }
            let delta = key == .brightnessUp ? Self.step : -Self.step
            let value = min(max(current + delta, 0), 1)
            guard backend.setBrightness(value, displayID: display.id) else {
                lastError = "无法调节 \(display.name) 亮度，请检查兼容显示器与硬件助手。"
                return false
            }
            lastError = nil
            notice = "\(display.name) 亮度 \(Int((value * 100).rounded()))%"
            return true
        case .volumeUp, .volumeDown:
            guard let current = backend.currentVolume() else {
                notice = "未发现可调音量的 HDMI/DisplayPort 音频输出。"
                return false
            }
            let delta = key == .volumeUp ? Self.step : -Self.step
            let value = min(max(current + delta, 0), 1)
            guard backend.setVolume(value) else {
                lastError = "无法调节 HDMI/DisplayPort 音量。"
                return false
            }
            lastError = nil
            notice = "HDMI/DisplayPort 音量 \(Int((value * 100).rounded()))%"
            return true
        case .mute:
            guard backend.toggleMute() else {
                lastError = "无法切换 HDMI/DisplayPort 静音状态。"
                return false
            }
            lastError = nil
            notice = "已切换 HDMI/DisplayPort 静音状态。"
            return true
        }
    }

    private func startMonitoring(persist: Bool) -> Bool {
        if isEnabled { return true }
        guard backend.accessibilityTrusted() else {
            backend.requestAccessibilityPrompt()
            lastError = "需要在系统设置 › 隐私与安全性 › 辅助功能中允许本应用，然后再开启外屏媒体键控制。"
            notice = nil
            isEnabled = false
            return false
        }
        let started = backend.startIntercepting { [weak self] key in
            self?.handleKey(key) ?? false
        }
        guard started else {
            lastError = "无法安装媒体键监听，请稍后重试。"
            notice = nil
            isEnabled = false
            return false
        }
        isEnabled = true
        lastError = nil
        if persist { defaults.set(true, forKey: Self.storageKey) }
        return true
    }
}
