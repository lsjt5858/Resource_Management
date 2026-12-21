import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceManagement

@MainActor
@Suite struct AppBehaviorPreferencesTests {
    @Test func preferenceDefaultsOffAndPersistsExplicitValues() throws {
        try withIsolatedDefaults { defaults in
            let preferences = AppBehaviorPreferences(defaults: defaults)
            #expect(AppBehaviorPreferences.defaultQuitClosesWindow == false)
            #expect(!preferences.quitClosesWindow)

            preferences.setQuitClosesWindow(true)
            #expect(preferences.quitClosesWindow)
            #expect(AppBehaviorPreferences(defaults: defaults).quitClosesWindow)
            #expect(defaults.bool(forKey: AppBehaviorPreferences.quitClosesWindowKey))

            preferences.setQuitClosesWindow(false)
            #expect(!preferences.quitClosesWindow)
            #expect(!AppBehaviorPreferences(defaults: defaults).quitClosesWindow)
        }
    }

    @Test func wrongTypedOrMissingValuesFallBackToOff() throws {
        try withIsolatedDefaults { defaults in
            let key = AppBehaviorPreferences.quitClosesWindowKey
            let preferences = AppBehaviorPreferences(defaults: defaults)
            #expect(!preferences.quitClosesWindow)

            let wrongValues: [(label: String, value: Any)] = [
                ("string", "true"),
                ("integer", 1),
                ("array", ["true"]),
                ("dictionary", ["enabled": true]),
                ("data", Data([1]))
            ]
            for wrong in wrongValues {
                defaults.set(wrong.value, forKey: key)
                #expect(!preferences.quitClosesWindow, "\(wrong.label) must not enable the preference")
            }

            defaults.removeObject(forKey: key)
            #expect(!preferences.quitClosesWindow)
        }
    }

    @Test func separateSuitesKeepIndependentValues() throws {
        let firstSuite = "ResourceManagement.F071.Preferences.\(UUID())"
        let secondSuite = "ResourceManagement.F071.Preferences.\(UUID())"
        let first = try #require(UserDefaults(suiteName: firstSuite))
        let second = try #require(UserDefaults(suiteName: secondSuite))
        defer {
            first.removePersistentDomain(forName: firstSuite)
            second.removePersistentDomain(forName: secondSuite)
        }

        AppBehaviorPreferences(defaults: first).setQuitClosesWindow(true)
        #expect(AppBehaviorPreferences(defaults: first).quitClosesWindow)
        #expect(!AppBehaviorPreferences(defaults: second).quitClosesWindow)

        AppBehaviorPreferences(defaults: second).setQuitClosesWindow(false)
        #expect(AppBehaviorPreferences(defaults: first).quitClosesWindow)
        #expect(!AppBehaviorPreferences(defaults: second).quitClosesWindow)
    }

    @Test func quitBehaviorMapsPreferenceToMenuEntriesAndActions() {
        #expect(AppQuitBehavior.action(quitClosesWindow: false) == .terminate)
        #expect(AppQuitBehavior.action(quitClosesWindow: true) == .closeKeyWindow)

        #expect(AppQuitBehavior.menuEntries(quitClosesWindow: false) == [
            AppQuitBehavior.MenuEntry(title: "退出资源管理", shortcut: "q", action: .terminate)
        ])
        #expect(AppQuitBehavior.menuEntries(quitClosesWindow: true) == [
            AppQuitBehavior.MenuEntry(title: "关闭窗口", shortcut: "q", action: .closeKeyWindow),
            AppQuitBehavior.MenuEntry(title: "退出资源管理", shortcut: nil, action: .terminate)
        ])
    }

    @Test func generalSettingsExposeLiveQuitWindowToggleInPlace() throws {
        let rows = try #require(SettingsAuxiliaryView.generalSections.first?.rows)
        #expect(rows.map(\.title) == ["界面语言", "登录时自动启动", "隐藏程序坞图标", "⌘Q 仅关闭窗口", "主窗口快捷键"])
        let row = rows[3]
        guard case .appQuitWindowToggle = row.control else {
            Issue.record("⌘Q row should use the live app preference toggle")
            return
        }
        #expect(row.description.contains("默认关闭"))
        #expect(row.description.contains("退出资源管理"))
        #expect(rows.filter {
            if case .appQuitWindowToggle = $0.control { return true }
            return false
        }.count == 1)
        guard case .interfaceLanguage = rows[0].control else {
            Issue.record("界面语言应使用真实偏好控件")
            return
        }
        guard case .launchAtLogin = rows[1].control else {
            Issue.record("登录时自动启动应使用真实登录项控件")
            return
        }
        guard case .hideDockIcon = rows[2].control else {
            Issue.record("隐藏程序坞图标应使用真实 Dock 控件")
            return
        }
        let placeholders = rows.filter {
            if case .unconfiguredToggle = $0.control { return true }
            return false
        }
        #expect(placeholders.isEmpty)
    }

    @Test func previewSettingsRendersOffscreenWithoutWritingStandardPreference() throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        try #require(app.activationPolicy() == .prohibited && !app.isActive)

        let standard = UserDefaults.standard
        let key = AppBehaviorPreferences.quitClosesWindowKey
        let before = standard.object(forKey: key)
        let hadValue = before != nil
        let beforeBool = before as? Bool

        let frame = CGRect(x: 0, y: 0, width: 700, height: 720)
        let host = NSHostingView(rootView: SettingsAuxiliaryView(active: .preferencesGeneral, navigate: { _ in }, preview: true)
            .frame(width: frame.width, height: frame.height))
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil }
        host.frame = frame
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        #expect(!window.isVisible && !app.isActive)

        let after = standard.object(forKey: key)
        #expect((after != nil) == hadValue)
        #expect((after as? Bool) == beforeBool)
    }

    private func withIsolatedDefaults(_ run: (UserDefaults) throws -> Void) throws {
        let suite = "ResourceManagement.F071.Preferences.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try run(defaults)
    }
}
