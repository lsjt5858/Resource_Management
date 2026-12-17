import AppKit
import CoreFoundation
import Foundation
import SwiftUI

/// Local app behavior preferences shared by the settings tab and the menu commands.
struct AppBehaviorPreferences {
    static let quitClosesWindowKey = "appBehavior.quitClosesWindow"
    static let defaultQuitClosesWindow = false

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Only an explicit boolean `true` enables the preference. Missing,
    /// mistyped or corrupt values fall back to the default off state.
    var quitClosesWindow: Bool {
        guard let stored = defaults.object(forKey: Self.quitClosesWindowKey),
              CFGetTypeID(stored as CFTypeRef) == CFBooleanGetTypeID() else {
            return Self.defaultQuitClosesWindow
        }
        return stored as? Bool ?? Self.defaultQuitClosesWindow
    }

    func setQuitClosesWindow(_ value: Bool) {
        defaults.set(value, forKey: Self.quitClosesWindowKey)
    }
}

enum AppQuitBehavior: Equatable {
    enum Action: Equatable {
        case closeKeyWindow
        case terminate
    }

    struct MenuEntry: Equatable {
        let title: String
        let shortcut: String?
        let action: Action
    }

    static let quitTitle = "退出资源管理"
    static let closeWindowTitle = "关闭窗口"

    static func action(quitClosesWindow: Bool) -> Action {
        quitClosesWindow ? .closeKeyWindow : .terminate
    }

    static func menuEntries(quitClosesWindow: Bool) -> [MenuEntry] {
        guard quitClosesWindow else {
            return [MenuEntry(title: quitTitle, shortcut: "q", action: .terminate)]
        }
        return [
            MenuEntry(title: closeWindowTitle, shortcut: "q", action: .closeKeyWindow),
            MenuEntry(title: quitTitle, shortcut: nil, action: .terminate)
        ]
    }

    @MainActor
    static func perform(_ action: Action) {
        switch action {
        case .closeKeyWindow:
            let app = NSApplication.shared
            let window = app.keyWindow ?? app.windows.first { $0.isVisible && $0.canBecomeKey }
            window?.performClose(nil)
        case .terminate:
            NSApplication.shared.terminate(nil)
        }
    }
}

/// Replaces the standard app termination menu so ⌘Q can either quit the app
/// (default) or only close the current window while keeping a shortcut-free
/// quit item available.
struct AppBehaviorCommands: Commands {
    @AppStorage(AppBehaviorPreferences.quitClosesWindowKey)
    private var quitClosesWindow = AppBehaviorPreferences.defaultQuitClosesWindow

    var body: some Commands {
        CommandGroup(replacing: .appTermination) {
            ForEach(AppQuitBehavior.menuEntries(quitClosesWindow: quitClosesWindow), id: \.title) { entry in
                if let shortcut = entry.shortcut, let key = shortcut.first {
                    Button(entry.title) { AppQuitBehavior.perform(entry.action) }
                        .keyboardShortcut(KeyEquivalent(key), modifiers: .command)
                } else {
                    Button(entry.title) { AppQuitBehavior.perform(entry.action) }
                }
            }
        }
    }
}
