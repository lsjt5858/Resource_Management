import AppKit
import Carbon
import ResourceCore
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor
@Suite struct GlobalShortcutControllerTests {
    private func makeDefaults() -> (suite: String, defaults: UserDefaults) {
        let suite = "ResourceManagement.F072.Controller.\(UUID())"
        return (suite, UserDefaults(suiteName: suite)!)
    }

    @Test func globalShortcutSetPerformsPersistsAndClears() throws {
        let (suite, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        var performed: [GlobalShortcutAction] = []
        let controller = GlobalShortcutController(
            defaults: defaults,
            registerSystemHotKeys: false,
            actionHandler: { performed.append($0) }
        )
        let cmdK = try #require(GlobalShortcut(modifiers: [.command], key: "k"))
        #expect(controller.configuration.binding(for: .keepAwake) == nil)

        #expect(controller.setShortcut(cmdK, for: .keepAwake))
        #expect(controller.configuration.binding(for: .keepAwake) == cmdK)
        #expect(controller.setShortcut(cmdK, for: .fanCooling) == false)
        #expect(controller.configuration.binding(for: .fanCooling) == nil)
        #expect(controller.setShortcut(cmdK, for: .externalDisplay) == false)

        controller.perform(.keepAwake)
        controller.perform(.fanCooling)
        #expect(performed == [.keepAwake])

        let reloaded = GlobalShortcutController(
            defaults: defaults,
            registerSystemHotKeys: false,
            actionHandler: { _ in }
        )
        #expect(reloaded.configuration.binding(for: .keepAwake) == cmdK)

        #expect(controller.clear(.keepAwake))
        #expect(controller.configuration.binding(for: .keepAwake) == nil)
        #expect(GlobalShortcutController.load(from: defaults).bindings.isEmpty)
    }

    @Test func globalShortcutDetectsResolvesConflictsAndResetsAll() throws {
        let (suite, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = GlobalShortcutController(
            defaults: defaults,
            registerSystemHotKeys: false,
            actionHandler: { _ in }
        )
        let cmdK = try #require(GlobalShortcut(modifiers: [.command], key: "k"))
        #expect(controller.setShortcut(cmdK, for: .mainWindow))
        #expect(controller.setShortcut(cmdK, for: .cleanScreen))
        #expect(controller.configuration.conflictingActions(for: .mainWindow) == [.cleanScreen])
        #expect(controller.configuration.conflictingActions(for: .cleanScreen) == [.mainWindow])
        #expect(controller.lastError?.contains("冲突") == true)

        let cleared = controller.resolveConflict(for: .mainWindow)
        #expect(cleared == [.cleanScreen])
        #expect(controller.configuration.binding(for: .cleanScreen) == nil)
        #expect(controller.configuration.binding(for: .mainWindow) == cmdK)
        #expect(controller.configuration.hasConflicts == false)
        #expect(controller.resolveConflict(for: .cleanScreen).isEmpty)

        let optionSpace = try #require(GlobalShortcut(modifiers: [.option], key: "space"))
        #expect(controller.setShortcut(optionSpace, for: .hideDesktop))
        #expect(controller.configuration.binding(for: .hideDesktop) == optionSpace)
        #expect(controller.resetAll())
        #expect(controller.configuration.bindings.isEmpty)
    }

    @Test func globalShortcutKeyMapRoundTripsSupportedKeysAndModifiers() throws {
        let expected: [(String, UInt32)] = [
            ("A", 0), ("M", 46), ("0", 29), ("Space", 49), ("Return", 36),
            ("Escape", 53), ("F1", 122), ("F12", 111), ("F20", 90),
            ("Left", 123), ("Right", 124), ("Up", 126), ("Down", 125)
        ]
        for (key, code) in expected {
            #expect(GlobalShortcutKeyMap.virtualKeyCode(for: key) == code)
            #expect(GlobalShortcutKeyMap.keyName(forKeyCode: UInt16(code)) == key)
        }
        #expect(GlobalShortcutKeyMap.virtualKeyCode(for: "Unknown") == nil)
        let modifiers: Set<GlobalShortcut.Modifier> = [.control, .option, .command]
        let mask = GlobalShortcutKeyMap.carbonModifiers(modifiers)
        #expect(mask & UInt32(controlKey) != 0)
        #expect(mask & UInt32(optionKey) != 0)
        #expect(mask & UInt32(cmdKey) != 0)
        #expect(mask & UInt32(shiftKey) == 0)
    }

    @Test func globalShortcutSettingsPreviewRendersWithoutRegisteringRealHotKeys() {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let host = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 760, height: 900),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        host.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: SettingsAuxiliaryView(
            active: .preferencesTools,
            navigate: { _ in },
            preview: true
        ))
        root.frame = CGRect(x: 0, y: 0, width: 760, height: 900)
        host.contentView = root
        root.layoutSubtreeIfNeeded()
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
    }
}
