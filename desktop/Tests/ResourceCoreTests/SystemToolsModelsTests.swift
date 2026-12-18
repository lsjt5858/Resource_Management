import Foundation
import Testing
@testable import ResourceCore

// F059 / F060 / F069 / F072 · 菜单栏与系统工具配置/状态模型。
// 全部只做内存状态与偏好计算，不修改系统电源/屏幕设置、不监听摄像头麦克风、不注册系统快捷键。

private func stCheck(_ value: Bool) {
    #expect(value)
}

// MARK: - F059 保持常亮与合盖任务

@Test func keepAwakeStartsTimedContinuousAndExpires() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var state = KeepAwakeSession.State(showsCoffeeIcon: true)
    #expect(!state.isActive && !state.isRunning && !state.isCoffeeIconVisible)

    stCheck(state.start(target: .screen, duration: .timed(minutes: 30), now: start))
    #expect(state.isActive && state.isRunning && !state.isPaused)
    #expect(state.target == .screen)
    #expect(state.startedAt == start)
    #expect(state.endsAt == start.addingTimeInterval(1800))
    #expect(state.isCoffeeIconVisible)
    stCheck(!state.start(target: .task, duration: .continuous, now: start))

    #expect(state.tick(
        now: start.addingTimeInterval(60),
        batteryPercent: 80,
        lidOverheated: false
    ) == .unchanged)
    #expect(state.tick(
        now: start.addingTimeInterval(1800),
        batteryPercent: 80,
        lidOverheated: false
    ) == .expired)
    #expect(!state.isActive && state.target == nil && state.endsAt == nil && state.startedAt == nil)
    #expect(!state.isCoffeeIconVisible)

    state.showsCoffeeIcon = false
    stCheck(state.start(target: .task, duration: .continuous, now: start))
    #expect(state.isActive)
    #expect(state.endsAt == nil)
    #expect(!state.isCoffeeIconVisible)
    #expect(state.tick(
        now: start.addingTimeInterval(86_400),
        batteryPercent: 50,
        lidOverheated: false
    ) == .unchanged)
    state.stop()
    #expect(!state.isActive && state.target == nil)

    var invalid = KeepAwakeSession.State()
    stCheck(!invalid.start(target: .screen, duration: .timed(minutes: 0), now: start))
    stCheck(!invalid.start(target: .screen, duration: .timed(minutes: -5), now: start))
    #expect(!invalid.isActive)
    #expect(KeepAwakeSession.Target.allCases.map(\.title) == ["保持屏幕", "保持任务", "屏幕与任务"])
    #expect(KeepAwakeSession.note.contains("不修改系统电源设置"))
}

@Test func keepAwakePausesLowBatteryLidOverheatAndResumes() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var state = KeepAwakeSession.State(showsCoffeeIcon: true)
    let limits = KeepAwakeSession.Limits(lowBatteryThresholdPercent: 20)
    #expect(limits.lowBatteryThresholdPercent == 20)
    #expect(KeepAwakeSession.Limits(lowBatteryThresholdPercent: 0).lowBatteryThresholdPercent == 1)
    #expect(KeepAwakeSession.Limits(lowBatteryThresholdPercent: 150).lowBatteryThresholdPercent == 100)

    stCheck(state.start(target: .both, duration: .timed(minutes: 60), now: start))
    #expect(state.tick(
        now: start.addingTimeInterval(10),
        batteryPercent: 15,
        lidOverheated: false,
        limits: limits
    ) == .paused(.lowBattery(percent: 15)))
    #expect(state.isPaused && !state.isRunning && state.isActive && state.isCoffeeIconVisible)
    #expect(state.target == .both)
    #expect(state.tick(
        now: start.addingTimeInterval(20),
        batteryPercent: 15,
        lidOverheated: false,
        limits: limits
    ) == .unchanged)
    #expect(state.tick(
        now: start.addingTimeInterval(30),
        batteryPercent: 50,
        lidOverheated: false,
        limits: limits
    ) == .resumed)
    #expect(!state.isPaused && state.isRunning)
    #expect(state.tick(
        now: start.addingTimeInterval(40),
        batteryPercent: 50,
        lidOverheated: false,
        limits: limits
    ) == .unchanged)

    #expect(state.tick(
        now: start.addingTimeInterval(50),
        batteryPercent: 50,
        lidOverheated: true,
        limits: limits
    ) == .paused(.lidOverheat))
    #expect(state.pausedReason == .lidOverheat)
    #expect(state.tick(
        now: start.addingTimeInterval(60),
        batteryPercent: 50,
        lidOverheated: true,
        limits: limits
    ) == .unchanged)
    // 同时满足低电量与合盖过热时，低电量优先。
    #expect(state.tick(
        now: start.addingTimeInterval(70),
        batteryPercent: 10,
        lidOverheated: true,
        limits: limits
    ) == .paused(.lowBattery(percent: 10)))
    #expect(state.tick(
        now: start.addingTimeInterval(80),
        batteryPercent: 50,
        lidOverheated: false,
        limits: limits
    ) == .resumed)

    // 暂停期间定时到达仍会结束会话。
    #expect(state.tick(
        now: start.addingTimeInterval(90),
        batteryPercent: 5,
        lidOverheated: false,
        limits: limits
    ) == .paused(.lowBattery(percent: 5)))
    #expect(state.tick(
        now: start.addingTimeInterval(3600),
        batteryPercent: 5,
        lidOverheated: false,
        limits: limits
    ) == .expired)
    #expect(!state.isActive && state.pausedReason == nil)
    #expect(KeepAwakeSession.PauseReason.lowBattery(percent: 10).message.contains("10%"))
    #expect(KeepAwakeSession.PauseReason.lidOverheat.message.contains("合盖过热"))
}

// MARK: - F060 清洁屏幕与锁键

@Test func cleanScreenSessionTimerManualExitAndPermission() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var state = CleanScreenSession.State()
    #expect(!state.isActive && !state.blocksSpecialKeys)
    #expect(state.permission == .unknown)

    stCheck(state.start(durationSeconds: 120, now: start, permission: .granted))
    #expect(state.isActive && state.blocksSpecialKeys)
    #expect(state.endsAt == start.addingTimeInterval(120))
    #expect(state.permission == .granted)
    stCheck(!state.start(durationSeconds: 60, now: start))
    #expect(state.tick(now: start.addingTimeInterval(119)) == nil)
    #expect(state.tick(now: start.addingTimeInterval(120)) == .timer)
    #expect(!state.isActive && !state.blocksSpecialKeys && state.endsAt == nil)

    stCheck(state.start(durationSeconds: nil, now: start, permission: .denied))
    #expect(state.isActive && !state.blocksSpecialKeys && state.endsAt == nil)
    state.setPermission(.granted)
    #expect(state.blocksSpecialKeys)
    #expect(state.exitManually() == .manual)
    #expect(!state.isActive && !state.blocksSpecialKeys)
    #expect(state.exitManually() == nil)

    #expect(CleanScreenSession.Permission.allCases.map(\.title) == [
        "未确认", "已授予辅助功能权限", "未授予辅助功能权限"
    ])
    #expect(CleanScreenSession.note.contains("不等同于垃圾清理"))
}

@Test func cleanScreenRejectsInvalidDurationsAndDuplicateStart() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var state = CleanScreenSession.State(permission: .granted)
    stCheck(!state.start(durationSeconds: 0, now: start))
    stCheck(!state.start(durationSeconds: -5, now: start))
    #expect(!state.isActive)

    stCheck(state.start(durationSeconds: 30, now: start))
    stCheck(!state.start(durationSeconds: 30, now: start))
    #expect(state.tick(now: start.addingTimeInterval(29)) == nil)
    #expect(state.tick(now: start.addingTimeInterval(31)) == .timer)
    #expect(state.tick(now: start.addingTimeInterval(32)) == nil)

    stCheck(state.start(durationSeconds: nil, now: start, permission: .unknown))
    #expect(!state.blocksSpecialKeys)
    #expect(state.exitManually() == .manual)
    #expect(state.permission == .unknown)
}

// MARK: - F069 摄像头与麦克风提醒偏好

@Test func privacyAlertPrefsMuteRestorePerAppAndDevice() {
    var prefs = PrivacyAlertPreferences.Preferences()
    #expect(prefs.mutedCount == 0)
    #expect(!prefs.isMuted(bundleID: "com.example.app", device: .camera))

    stCheck(prefs.mute(bundleID: " com.example.app ", device: .camera))
    stCheck(prefs.mute(bundleID: "com.example.app", device: .camera))
    #expect(prefs.isMuted(bundleID: "com.example.app", device: .camera))
    #expect(!prefs.isMuted(bundleID: "com.example.app", device: .microphone))
    #expect(prefs.mutedBundleIDs(for: .camera) == ["com.example.app"])
    #expect(prefs.mutedCount == 1)

    stCheck(prefs.mute(bundleID: "com.example.beta", device: .camera))
    stCheck(prefs.mute(bundleID: "com.example.voice", device: .microphone))
    #expect(prefs.mutedBundleIDs(for: .camera) == ["com.example.app", "com.example.beta"])
    #expect(prefs.mutedBundleIDs(for: .microphone) == ["com.example.voice"])
    #expect(prefs.mutedCount == 3)

    stCheck(prefs.restore(bundleID: "com.example.app", device: .camera))
    stCheck(!prefs.restore(bundleID: "com.example.app", device: .camera))
    #expect(prefs.mutedBundleIDs(for: .camera) == ["com.example.beta"])
    #expect(prefs.mutedCount == 2)

    for bad in ["", "  ", "unknown", "bad id", "a/b", "a\\b"] {
        stCheck(!prefs.mute(bundleID: bad, device: .microphone))
    }
    #expect(!prefs.isMuted(bundleID: "unknown", device: .camera))

    prefs.restoreAll(device: .camera)
    #expect(prefs.mutedBundleIDs(for: .camera).isEmpty)
    #expect(prefs.mutedBundleIDs(for: .microphone) == ["com.example.voice"])
    #expect(prefs.mutedCount == 1)
    prefs.restoreAll()
    #expect(prefs.mutedCount == 0)
    #expect(PrivacyAlertPreferences.Device.allCases.map(\.title) == ["摄像头", "麦克风"])
    #expect(PrivacyAlertPreferences.note.contains("不记录音视频"))
}

@Test func privacyAlertPrefsPersistenceIsolatedAndFiltersInvalid() throws {
    let suite = "ResourceManagement.F069.Preferences.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let empty = PrivacyAlertPreferences.load(from: defaults)
    #expect(empty.mutedCount == 0)

    var prefs = PrivacyAlertPreferences.Preferences()
    stCheck(prefs.mute(bundleID: "com.b", device: .camera))
    stCheck(prefs.mute(bundleID: "com.a", device: .camera))
    stCheck(prefs.mute(bundleID: "com.m", device: .microphone))
    PrivacyAlertPreferences.save(prefs, to: defaults)
    #expect(defaults.stringArray(forKey: PrivacyAlertPreferences.Device.camera.storageKey) == ["com.a", "com.b"])
    #expect(defaults.stringArray(forKey: PrivacyAlertPreferences.Device.microphone.storageKey) == ["com.m"])
    #expect(PrivacyAlertPreferences.load(from: defaults) == prefs)
    #expect(PrivacyAlertPreferences.Device.camera.storageKey == "privacyAlertMuted.camera")

    defaults.set(["unknown", "bad id", "com.ok", "com.ok"], forKey: PrivacyAlertPreferences.Device.camera.storageKey)
    let filtered = PrivacyAlertPreferences.load(from: defaults)
    #expect(filtered.mutedBundleIDs(for: .camera) == ["com.ok"])

    let cleared = PrivacyAlertPreferences.Preferences()
    PrivacyAlertPreferences.save(cleared, to: defaults)
    #expect(defaults.object(forKey: PrivacyAlertPreferences.Device.camera.storageKey) == nil)
    #expect(defaults.object(forKey: PrivacyAlertPreferences.Device.microphone.storageKey) == nil)
}

// MARK: - F072 全局快捷键

@Test func globalShortcutNormalizesAndRejectsInvalidCombos() throws {
    let cmdK = try #require(GlobalShortcut(modifiers: [.command], key: "k"))
    #expect(cmdK.key == "K")
    #expect(cmdK.display == "⌘K")

    let combo = try #require(GlobalShortcut(modifiers: [.command, .option, .shift], key: "1"))
    #expect(combo.display == "⌥⇧⌘1")
    #expect(GlobalShortcut(modifiers: [.control], key: "f12")?.key == "F12")
    #expect(GlobalShortcut(modifiers: [.option], key: " space ")?.key == "Space")
    #expect(GlobalShortcut(modifiers: [.command], key: "escape")?.key == "Escape")
    #expect(GlobalShortcut(modifiers: [.control], key: "return")?.key == "Return")
    #expect(GlobalShortcut(modifiers: [.option], key: "1")?.key == "1")

    #expect(GlobalShortcut(modifiers: [.shift], key: "K") == nil)
    #expect(GlobalShortcut(modifiers: [], key: "K") == nil)
    #expect(GlobalShortcut(modifiers: [.command], key: "") == nil)
    #expect(GlobalShortcut(modifiers: [.command], key: "💥") == nil)
    #expect(GlobalShortcut(modifiers: [.command], key: "F21") == nil)
    #expect(GlobalShortcut(modifiers: [.command], key: "F0") == nil)
    #expect(GlobalShortcut(modifiers: [.command], key: "ab") == nil)
    #expect(GlobalShortcut.Modifier.allCases.map(\.symbol) == ["⌃", "⌥", "⇧", "⌘"])
}

@Test func shortcutConfigurationDetectsConflictsResetsAndResolves() throws {
    let cmdK = try #require(GlobalShortcut(modifiers: [.command], key: "k"))
    let cmdShiftM = try #require(GlobalShortcut(modifiers: [.command, .shift], key: "m"))
    let optionSpace = try #require(GlobalShortcut(modifiers: [.option], key: "space"))
    let defaults: [GlobalShortcutAction: GlobalShortcut] = [
        .mainWindow: cmdK,
        .menuPanel: cmdShiftM
    ]
    var config = ShortcutConfiguration(defaults: defaults)
    #expect(config.binding(for: .mainWindow) == cmdK)
    #expect(config.binding(for: .cleanScreen) == nil)
    #expect(!config.hasConflicts && config.conflicts.isEmpty)

    config.set(cmdK, for: .cleanScreen)
    #expect(config.conflicts[cmdK] == [.mainWindow, .cleanScreen])
    #expect(config.conflictingActions(for: .cleanScreen) == [.mainWindow])
    #expect(config.conflictingActions(for: .mainWindow) == [.cleanScreen])
    #expect(config.conflictingActions(for: .menuPanel).isEmpty)
    #expect(config.hasConflicts)

    let cleared = config.resolveConflict(for: cmdK, keeping: .mainWindow)
    #expect(cleared == [.cleanScreen])
    #expect(config.binding(for: .cleanScreen) == nil)
    #expect(!config.hasConflicts)
    let noResolution = config.resolveConflict(for: cmdK, keeping: .menuPanel)
    #expect(noResolution.isEmpty)

    config.set(optionSpace, for: .hideDesktop)
    #expect(config.binding(for: .hideDesktop) == optionSpace)
    config.clear(.hideDesktop)
    #expect(config.binding(for: .hideDesktop) == nil)
    config.set(optionSpace, for: .keepAwake)
    config.set(nil, for: .keepAwake)
    #expect(config.binding(for: .keepAwake) == nil)

    config.set(optionSpace, for: .mainWindow)
    #expect(config.binding(for: .mainWindow) == optionSpace)
    config.reset(.mainWindow)
    #expect(config.binding(for: .mainWindow) == cmdK)
    config.reset(.cleanScreen)
    #expect(config.binding(for: .cleanScreen) == nil)

    config.set(optionSpace, for: .mainWindow)
    config.resetAll()
    #expect(config.binding(for: .mainWindow) == cmdK)
    #expect(config.binding(for: .menuPanel) == cmdShiftM)
    #expect(config.binding(for: .hideDesktop) == nil)
}

@Test func shortcutCatalogActionsAndTitlesStable() {
    #expect(GlobalShortcutAction.allCases.map(\.title) == [
        "主窗口", "菜单栏面板", "保持常亮", "清洁屏幕", "风扇降温", "隐藏桌面", "外接显示器"
    ])
    #expect(GlobalShortcutAction.allCases.count == 7)
    #expect(GlobalShortcutAction.mainWindow.id == "mainWindow")
    #expect(GlobalShortcutCatalog.note.contains("不注册系统热键"))
}
