import AppKit
import Carbon
import ResourceCore

/// 全局快捷键键名与 macOS 虚拟键码、Carbon 修饰键的映射。
enum GlobalShortcutKeyMap {
    private static let keyToCode: [String: UInt32] = [
        "A": 0, "S": 1, "D": 2, "F": 3, "H": 4, "G": 5, "Z": 6, "X": 7, "C": 8, "V": 9,
        "B": 11, "Q": 12, "W": 13, "E": 14, "R": 15, "Y": 16, "T": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26, "8": 28, "0": 29,
        "O": 31, "U": 32, "I": 34, "P": 35, "L": 37, "J": 38, "K": 40, "N": 45, "M": 46,
        "Return": 36, "Tab": 48, "Space": 49, "Backspace": 51, "Escape": 53, "Delete": 117,
        "F1": 122, "F2": 120, "F3": 99, "F4": 118, "F5": 96, "F6": 97, "F7": 98, "F8": 100,
        "F9": 101, "F10": 109, "F11": 103, "F12": 111, "F13": 105, "F14": 107, "F15": 113,
        "F16": 106, "F17": 64, "F18": 79, "F19": 80, "F20": 90,
        "Up": 126, "Down": 125, "Left": 123, "Right": 124
    ]

    private static let codeToKey: [UInt32: String] = Dictionary(
        uniqueKeysWithValues: keyToCode.map { ($0.value, $0.key) }
    )

    static func virtualKeyCode(for key: String) -> UInt32? {
        keyToCode[key]
    }

    static func keyName(forKeyCode keyCode: UInt16) -> String? {
        codeToKey[UInt32(keyCode)]
    }

    static func carbonModifiers(_ modifiers: Set<GlobalShortcut.Modifier>) -> UInt32 {
        var mask: UInt32 = 0
        if modifiers.contains(.control) { mask |= UInt32(controlKey) }
        if modifiers.contains(.option) { mask |= UInt32(optionKey) }
        if modifiers.contains(.shift) { mask |= UInt32(shiftKey) }
        if modifiers.contains(.command) { mask |= UInt32(cmdKey) }
        return mask
    }

    static func shortcut(from event: NSEvent) -> GlobalShortcut? {
        let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
        var modifiers: Set<GlobalShortcut.Modifier> = []
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.command) { modifiers.insert(.command) }
        guard let key = keyName(forKeyCode: event.keyCode) else { return nil }
        return GlobalShortcut(modifiers: modifiers, key: key)
    }
}

/// 录制快捷键时的本地事件监听：Esc 取消，有效组合键回调，无效组合提示。
@MainActor
final class GlobalShortcutRecorder: ObservableObject {
    enum Result {
        case captured(GlobalShortcut)
        case invalid
        case cancelled
    }

    @Published private(set) var recordingAction: GlobalShortcutAction?
    private var monitor: Any?
    private var completion: ((Result) -> Void)?

    func begin(for action: GlobalShortcutAction, completion: @escaping (Result) -> Void) {
        cancel()
        recordingAction = action
        self.completion = completion
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            let result: Result
            if event.keyCode == 53 {
                result = .cancelled
            } else if let shortcut = GlobalShortcutKeyMap.shortcut(from: event) {
                result = .captured(shortcut)
            } else {
                result = .invalid
            }
            MainActor.assumeIsolated {
                self.finish(result)
            }
            return nil
        }
    }

    func cancel() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        recordingAction = nil
        completion = nil
    }

    private func finish(_ result: Result) {
        let callback = completion
        cancel()
        callback?(result)
    }
}
