import AppKit
import ApplicationServices
import Combine
import Foundation
import ResourceCore

enum FinderCutKey: Equatable, Sendable {
    case cut
    case paste
}

enum FinderCutMoveError: Error, Equatable, Sendable {
    case invalidSelection
    case invalidDestination
    case protectedSource(String)
    case missingSource(String)
    case destinationConflict(String)
    case moveFailed(String)

    var message: String {
        switch self {
        case .invalidSelection: return "访达中没有可移动的选中项。"
        case .invalidDestination: return "无法确定访达当前文件夹。"
        case .protectedSource(let name): return "不能移动受保护的位置：\(name)。"
        case .missingSource(let name): return "所选文件已不存在：\(name)。"
        case .destinationConflict(let name): return "目标文件夹已有同名项目：\(name)，未覆盖。"
        case .moveFailed(let name): return "移动失败：\(name)。"
        }
    }
}

@MainActor
protocol FinderCutMoveBackend: AnyObject {
    func accessibilityTrusted() -> Bool
    func requestAccessibilityPrompt()
    func startIntercepting(handler: @escaping (FinderCutKey) -> Bool) -> Bool
    func stopIntercepting()
    func finderSelectionPaths() -> [String]
    func finderDestinationPath() -> String?
    func moveItems(atPaths paths: [String], toDirectory destination: String) -> Result<Int, FinderCutMoveError>
}

/// F063 · 访达剪切移动真实控制器。
///
/// - 默认关闭；开启前检查辅助功能权限，未授权时请求系统提示且保持关闭；
/// - 开启后仅当访达为前台应用时拦截 ⌘X / ⌘V：⌘X 记录访达当前选中项，⌘V 将记录项移到当前文件夹；
/// - 不覆盖同名项，不移动 `/` 或用户主目录，出错保留标记并提示；
/// - 偏好持久化到 `UserDefaults`，关闭时移除事件监听并清空剪切标记。
@MainActor
final class FinderCutMoveController: ObservableObject {
    static let shared = FinderCutMoveController()

    @Published private(set) var isEnabled = false
    @Published private(set) var cutPaths: [String] = []
    @Published private(set) var notice: String?
    @Published private(set) var lastError: String?

    private let backend: FinderCutMoveBackend
    private let defaults: UserDefaults
    private let registerOnInit: Bool
    private static let storageKey = "finderCutMove.enabled"

    init(
        backend: FinderCutMoveBackend = SystemFinderCutMoveBackend(),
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
        cutPaths = []
        isEnabled = false
        defaults.set(false, forKey: Self.storageKey)
        notice = nil
        lastError = nil
    }

    /// 事件回调：返回 true 表示消费该按键事件，不再交给访达默认处理。
    func handleKey(_ key: FinderCutKey) -> Bool {
        guard isEnabled else { return false }
        switch key {
        case .cut:
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.captureCutSelection()
                }
            }
            return true
        case .paste:
            guard !cutPaths.isEmpty else { return false }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.pasteCutItems()
                }
            }
            return true
        }
    }

    func captureCutSelection() {
        let paths = backend.finderSelectionPaths()
        cutPaths = paths
        lastError = nil
        if paths.isEmpty {
            notice = "访达中没有选中的文件，未标记剪切。"
        } else {
            notice = "已标记剪切 \(paths.count) 项；在访达按 ⌘V 移动到当前文件夹。"
        }
    }

    func pasteCutItems() {
        guard !cutPaths.isEmpty else { return }
        guard let destination = backend.finderDestinationPath() else {
            lastError = FinderCutMoveError.invalidDestination.message
            notice = nil
            return
        }
        switch backend.moveItems(atPaths: cutPaths, toDirectory: destination) {
        case .success(let moved):
            lastError = nil
            notice = moved == 0
                ? "所选项目已在当前文件夹，无需移动。"
                : "已移动 \(moved) 项到 \(destination)。"
            cutPaths = []
        case .failure(let error):
            lastError = error.message
            notice = nil
        }
    }

    private func startMonitoring(persist: Bool) -> Bool {
        if isEnabled { return true }
        guard backend.accessibilityTrusted() else {
            backend.requestAccessibilityPrompt()
            lastError = "需要在系统设置 › 隐私与安全性 › 辅助功能中允许本应用，然后再开启访达剪切。"
            notice = nil
            isEnabled = false
            return false
        }
        let started = backend.startIntercepting { [weak self] key in
            self?.handleKey(key) ?? false
        }
        guard started else {
            lastError = "无法安装访达快捷键监听，请稍后重试。"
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

/// 真实后端：辅助功能权限检查 + CGEvent tap + Finder AppleScript 定位 + FileManager 移动。
@MainActor
final class SystemFinderCutMoveBackend: FinderCutMoveBackend {
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var handlerBox: FinderCutHandlerBox?

    func accessibilityTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    func requestAccessibilityPrompt() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    func startIntercepting(handler: @escaping (FinderCutKey) -> Bool) -> Bool {
        stopIntercepting()
        let box = FinderCutHandlerBox(handler: handler)
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard type == .keyDown, let userInfo else {
                    return Unmanaged.passUnretained(event)
                }
                let box = Unmanaged<FinderCutHandlerBox>.fromOpaque(userInfo).takeUnretainedValue()
                let flags = event.flags
                let hasCommand = flags.contains(.maskCommand)
                let hasOtherModifiers = flags.contains(.maskControl)
                    || flags.contains(.maskAlternate)
                    || flags.contains(.maskShift)
                guard hasCommand, !hasOtherModifiers else {
                    return Unmanaged.passUnretained(event)
                }
                guard let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                      bundleID == "com.apple.finder" else {
                    return Unmanaged.passUnretained(event)
                }
                let key: FinderCutKey
                let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
                switch keyCode {
                case 7: key = .cut
                case 9: key = .paste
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

    func finderSelectionPaths() -> [String] {
        let script = """
        tell application "Finder"
            try
                set theSel to selection as alias list
                if (count of theSel) is 0 then return ""
                set out to ""
                repeat with f in theSel
                    if out is not "" then set out to out & linefeed
                    set out to out & (POSIX path of f)
                end repeat
                return out
            on error
                return ""
            end try
        end tell
        """
        guard let output = runAppleScript(script) else { return [] }
        return output
            .split(separator: "\n")
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    func finderDestinationPath() -> String? {
        let script = """
        tell application "Finder"
            try
                if (count of Finder windows) > 0 then
                    return POSIX path of (target of front window as alias)
                else
                    return POSIX path of (path to desktop folder)
                end if
            on error
                return ""
            end try
        end tell
        """
        guard let output = runAppleScript(script), !output.isEmpty else { return nil }
        return output
    }

    func moveItems(atPaths paths: [String], toDirectory destination: String) -> Result<Int, FinderCutMoveError> {
        let fileManager = FileManager.default
        let destinationURL = URL(fileURLWithPath: destination, isDirectory: true).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: destinationURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return .failure(.invalidDestination)
        }
        let home = fileManager.homeDirectoryForCurrentUser.standardizedFileURL
        var sources: [URL] = []
        for path in paths {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard url.path != "/", url != home else {
                return .failure(.protectedSource(url.lastPathComponent))
            }
            guard fileManager.fileExists(atPath: url.path) else {
                let name = url.lastPathComponent
                return .failure(.missingSource(name))
            }
            sources.append(url)
        }
        guard !sources.isEmpty else { return .failure(.invalidSelection) }
        let toMove = sources.filter { $0.deletingLastPathComponent().standardizedFileURL != destinationURL }
        for source in toMove {
            let target = destinationURL.appendingPathComponent(source.lastPathComponent)
            if fileManager.fileExists(atPath: target.path) {
                return .failure(.destinationConflict(source.lastPathComponent))
            }
        }
        var moved = 0
        for source in toMove {
            let target = destinationURL.appendingPathComponent(source.lastPathComponent)
            do {
                try fileManager.moveItem(at: source, to: target)
                moved += 1
            } catch {
                return .failure(.moveFailed(source.lastPathComponent))
            }
        }
        return .success(moved)
    }

    private func runAppleScript(_ source: String) -> String? {
        guard let script = NSAppleScript(source: source) else { return nil }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        guard error == nil else { return nil }
        return result.stringValue
    }
}

@MainActor
private final class FinderCutHandlerBox {
    let handler: (FinderCutKey) -> Bool

    init(handler: @escaping (FinderCutKey) -> Bool) {
        self.handler = handler
    }
}
