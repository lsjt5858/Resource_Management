import Foundation
import Testing
@testable import ResourceCore

// F062 / F064 / F067 / F068 · 桌面、显示器、风扇与电池控制状态模型。
// 全部只做内存状态计算，不修改桌面、显示器供电、风扇或电池充电硬件。

private func dhCheck(_ value: Bool) {
    #expect(value)
}

// MARK: - F062 隐藏桌面图标和小组件

@Test func desktopVisibilityHideRestoresOriginalWidgetSetting() {
    let original = DesktopVisibilityState.Snapshot(iconsHidden: false, widgetsHidden: true)
    var state = DesktopVisibilityState.State(original: original)
    #expect(!state.isHidden)
    #expect(state.current == original)
    #expect(state.original == original)

    dhCheck(state.hide())
    #expect(state.isHidden)
    #expect(state.current == DesktopVisibilityState.Snapshot(iconsHidden: true, widgetsHidden: true))
    #expect(state.original == original)
    dhCheck(!state.hide())
    #expect(state.current == DesktopVisibilityState.Snapshot(iconsHidden: true, widgetsHidden: true))

    dhCheck(state.restore())
    #expect(!state.isHidden)
    #expect(state.current == original)
    dhCheck(!state.restore())

    let bothHidden = DesktopVisibilityState.Snapshot(iconsHidden: true, widgetsHidden: true)
    var alreadyHidden = DesktopVisibilityState.State(original: bothHidden)
    #expect(alreadyHidden.isHidden)
    dhCheck(!alreadyHidden.hide())
    dhCheck(!alreadyHidden.restore())
    #expect(alreadyHidden.current == bothHidden)

    var fresh = DesktopVisibilityState.State()
    dhCheck(fresh.hide())
    #expect(fresh.current == DesktopVisibilityState.Snapshot(iconsHidden: true, widgetsHidden: true))
    dhCheck(fresh.restore())
    #expect(fresh.current == DesktopVisibilityState.Snapshot(iconsHidden: false, widgetsHidden: false))
    #expect(DesktopVisibilityState.note.contains("不删除文件"))
}

// MARK: - F064 外接或内建屏幕开关

@Test func displayPowerPlanKeepsOneDisplayOnAndRejectsUnknown() {
    let builtIn = DisplayPowerPlan.Display(id: "builtin", name: "内建视网膜", kind: .builtIn, isOn: true)
    let external = DisplayPowerPlan.Display(id: "ext1", name: "外接 4K", kind: .external, isOn: true)
    var state = DisplayPowerPlan.State(displays: [builtIn, external])
    #expect(state.onDisplays.map(\.id) == ["builtin", "ext1"])
    #expect(state.canTurnOff("builtin"))
    #expect(state.canTurnOff("missing") == false)

    dhCheck(state.turnOff("builtin") == .changed(displayID: "builtin", isOn: false))
    #expect(state.onDisplays.map(\.id) == ["ext1"])
    #expect(!state.canTurnOff("ext1"))
    dhCheck(state.turnOff("ext1") == .rejected(.cannotTurnOffLastDisplay))
    #expect(state.displays[1].isOn)
    dhCheck(state.turnOff("missing") == .rejected(.unknownDisplay("missing")))
    dhCheck(state.turnOff("builtin") == .unchanged)

    dhCheck(state.turnOn("builtin") == .changed(displayID: "builtin", isOn: true))
    dhCheck(state.turnOn("ext1") == .unchanged)
    dhCheck(state.turnOn("missing") == .rejected(.unknownDisplay("missing")))
    #expect(state.displays.map(\.id) == ["builtin", "ext1"])
    #expect(DisplayPowerPlan.Kind.allCases.map(\.title) == ["内建屏幕", "外接屏幕"])

    var noneOn = DisplayPowerPlan.State(displays: [
        .init(id: "a", name: "A", kind: .builtIn, isOn: false)
    ])
    dhCheck(noneOn.turnOff("a") == .unchanged)
    dhCheck(noneOn.turnOn("a") == .changed(displayID: "a", isOn: true))
    dhCheck(noneOn.turnOff("a") == .rejected(.cannotTurnOffLastDisplay))
    #expect(DisplayPowerPlan.Issue.cannotTurnOffLastDisplay.message.contains("至少"))
    #expect(DisplayPowerPlan.note.contains("不断开供电"))
}

// MARK: - F067 风扇调速与回交系统

@Test func fanControlStateAppliesModesRestoresOnCoolDownAndRejectsUnavailable() {
    var state = FanControlState.State(availability: .available)
    #expect(state.mode == .systemAuto)
    dhCheck(state.requestMode(.cooling) == .applied(.cooling))
    dhCheck(state.requestMode(.cooling) == .unchanged)
    dhCheck(state.requestMode(.maxCooling) == .applied(.maxCooling))

    dhCheck(!state.sampleTemperature(65))
    #expect(state.mode == .maxCooling)
    dhCheck(state.sampleTemperature(60))
    #expect(state.mode == .systemAuto)
    dhCheck(!state.sampleTemperature(50))

    dhCheck(state.requestMode(.cooling) == .applied(.cooling))
    dhCheck(state.returnToSystem())
    #expect(state.mode == .systemAuto)
    dhCheck(!state.returnToSystem())

    state.autoRestoreOnCoolDown = false
    dhCheck(state.requestMode(.maxCooling) == .applied(.maxCooling))
    dhCheck(!state.sampleTemperature(20))
    #expect(state.mode == .maxCooling)
    dhCheck(state.requestMode(.systemAuto) == .applied(.systemAuto))

    let invalidThreshold = FanControlState.State(availability: .available, coolDownThresholdCelsius: .nan)
    #expect(invalidThreshold.coolDownThresholdCelsius == 60)
    #expect(FanControlState.Mode.allCases.map(\.title) == ["自动", "降温", "强冷"])
    #expect(FanControlState.note.contains("不调用硬件接口"))

    let unavailableCases: [FanControlState.Availability] = [
        .noFan, .unsupportedHardware, .insufficientControl, .helperNotInstalled
    ]
    for availability in unavailableCases {
        var blocked = FanControlState.State(availability: availability)
        dhCheck(blocked.requestMode(.cooling) == .rejected(availability))
        dhCheck(blocked.requestMode(.maxCooling) == .rejected(availability))
        dhCheck(blocked.requestMode(.systemAuto) == .unchanged)
        #expect(blocked.mode == .systemAuto)
        #expect(!availability.isAvailable)
        dhCheck(!blocked.sampleTemperature(10))
    }
    #expect(FanControlState.Availability.insufficientControl.message.contains("控制权不足"))
    #expect(FanControlState.Availability.helperNotInstalled.message.contains("不适用"))
}

// MARK: - F068 电池充电上限与临时充满

@Test func batteryChargeLimitLimitsEnablesTempFullAndRestoresDefault() {
    var state = BatteryChargeLimitState.State(availability: .available)
    #expect(state.mode == .systemDefault)
    #expect(state.isApplicable)
    #expect(!state.isLimiting)
    #expect(state.limitPercent == 80)

    dhCheck(state.startTemporaryFullCharge() == .rejected(.limitNotEnabled))
    dhCheck(state.enableLimit() == .applied(.limitEnabled))
    #expect(state.isLimiting)
    dhCheck(state.enableLimit() == .unchanged)
    dhCheck(state.startTemporaryFullCharge() == .applied(.temporaryFullCharge))
    #expect(state.mode == .temporaryFullCharge)
    #expect(state.isLimiting)
    dhCheck(state.startTemporaryFullCharge() == .unchanged)
    dhCheck(state.enableLimit() == .unchanged)

    dhCheck(state.completeTemporaryFullCharge() == .applied(.limitEnabled))
    #expect(state.mode == .limitEnabled)
    dhCheck(state.completeTemporaryFullCharge() == .unchanged)
    dhCheck(state.restoreSystemDefault())
    #expect(state.mode == .systemDefault)
    dhCheck(!state.restoreSystemDefault())
    dhCheck(state.startTemporaryFullCharge() == .rejected(.limitNotEnabled))

    #expect(BatteryChargeLimitState.State(
        availability: .available, limitPercent: 40
    ).limitPercent == 50)
    #expect(BatteryChargeLimitState.State(
        availability: .available, limitPercent: 100
    ).limitPercent == 95)
    #expect(BatteryChargeLimitState.Mode.allCases.map(\.title) == ["系统默认", "限制充电", "临时充满"])
    #expect(BatteryChargeLimitState.note.contains("不修改系统充电设置"))
}

@Test func batteryChargeLimitRejectsUnavailableAndTempFullWithoutLimit() {
    let unavailableCases: [BatteryChargeLimitState.Availability] = [
        .noBattery, .unsupportedHardware, .helperNotInstalled, .insufficientControl
    ]
    for availability in unavailableCases {
        var state = BatteryChargeLimitState.State(availability: availability)
        #expect(!state.isApplicable)
        dhCheck(state.enableLimit() == .rejected(.availability(availability)))
        dhCheck(state.startTemporaryFullCharge() == .rejected(.availability(availability)))
        dhCheck(state.completeTemporaryFullCharge() == .unchanged)
        dhCheck(!state.restoreSystemDefault())
        #expect(state.mode == .systemDefault)
        #expect(availability.message.contains("不适用")
            || availability.message.contains("不支持")
            || availability.message.contains("不可用"))
    }
    #expect(BatteryChargeLimitState.Rejection.limitNotEnabled.message.contains("启用充电上限"))
    #expect(BatteryChargeLimitState.Rejection.availability(.noBattery).message.contains("没有内置电池"))
}
