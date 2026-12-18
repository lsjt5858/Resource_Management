import Foundation
import Testing
@testable import ResourceCore

// F031 / F032 / F033 · 更新交接、命令行队列与批量更新追踪模型。
// 全部只做内存计划与状态流转，不下载、不安装、不执行 brew/CLI、不退出或关闭任何应用。

private func accept(_ value: Bool) {
    #expect(value)
}

// MARK: - F031 应用更新交接

@Test func updateHandoffPlansDirectInstallWhenPackageVerifiedAndNewer() {
    let plan = AppUpdateHandoffPlanner.plan(for: .init(
        appName: "示例应用",
        source: .directDownload,
        packageVerified: true,
        isVersionNewer: true,
        isPackageInstaller: false
    ))
    #expect(plan.appName == "示例应用")
    #expect(plan.handoff == .directInstall)
    #expect(plan.requiresManualStep == false)
    #expect(plan.reasons == [
        "安装包已通过校验。",
        "可用版本高于已安装版本。",
        "条件满足，可直接安装更新包。"
    ])
    #expect(plan.warnings.isEmpty)
    #expect(AppUpdateHandoffPlanner.Source.allCases.map(\.title) == [
        "App Store", "Homebrew cask", "App 自带更新器", "直接下载", "未知来源"
    ])
    #expect(AppUpdateHandoffPlanner.Handoff.directInstall.title == "直接安装")
    #expect(AppUpdateHandoffPlanner.Handoff.directInstall.requiresManualStep == false)
    #expect(AppUpdateHandoffPlanner.note.contains("不下载"))
}

@Test func updateHandoffFallsBackToSystemInstallerVendorUpdaterWebsiteOrManual() {
    let installer = AppUpdateHandoffPlanner.plan(for: .init(
        appName: "安装器更新",
        source: .directDownload,
        packageVerified: true,
        isVersionNewer: true,
        isPackageInstaller: true
    ))
    #expect(installer.handoff == .systemInstaller)
    #expect(installer.requiresManualStep)
    #expect(installer.reasons.contains("交由系统安装器完成安装。"))
    #expect(installer.handoff.title == "交给系统安装器")

    let vendor = AppUpdateHandoffPlanner.plan(for: .init(
        appName: "自带更新器",
        source: .directDownload,
        packageVerified: false,
        isVersionNewer: true,
        hasVendorUpdater: true,
        officialWebsiteURL: "https://example.com/download"
    ))
    #expect(vendor.handoff == .vendorUpdater)
    #expect(vendor.requiresManualStep)
    #expect(vendor.reasons.contains("检测到 App 自带更新器，交由更新器处理。"))
    #expect(vendor.warnings.contains("安装包未通过校验，不直接安装。"))
    #expect(vendor.handoff.title == "打开 App 自带更新器")

    let website = AppUpdateHandoffPlanner.plan(for: .init(
        appName: "官网下载",
        source: .directDownload,
        packageVerified: true,
        isVersionNewer: false,
        officialWebsiteURL: "https://example.com/download"
    ))
    #expect(website.handoff == .vendorWebsite)
    #expect(website.requiresManualStep)
    #expect(website.reasons.contains("打开官方网页由用户手动下载。"))
    #expect(website.warnings.contains("版本未确认较新，不直接安装。"))
    #expect(website.handoff.title == "打开官网下载")

    let manual = AppUpdateHandoffPlanner.plan(for: .init(
        appName: "手动处理",
        source: .directDownload,
        packageVerified: false,
        isVersionNewer: false,
        officialWebsiteURL: "http://example.com/download"
    ))
    #expect(manual.handoff == .manualReview("安装包校验或版本条件未满足，且无外部接力路径"))
    #expect(manual.requiresManualStep)
    #expect(manual.warnings.count == 2)
    #expect(manual.handoff.title.contains("需人工处理"))
}

@Test func updateHandoffRespectsAppStoreHomebrewAndUnknownSources() {
    let store = AppUpdateHandoffPlanner.plan(for: .init(
        appName: "商店应用",
        source: .appStore,
        packageVerified: true,
        isVersionNewer: true
    ))
    #expect(store.handoff == .appStore)
    #expect(store.requiresManualStep)
    #expect(store.reasons == ["来源为 App Store，交由 App Store 处理更新。"])
    #expect(store.handoff.title == "打开 App Store")

    let brew = AppUpdateHandoffPlanner.plan(for: .init(
        appName: "命令行应用",
        source: .homebrewCask,
        caskToken: " example-tool "
    ))
    #expect(brew.handoff == .homebrewBrewUpgrade(token: "example-tool"))
    #expect(brew.handoff.title == "交给 Homebrew 升级（example-tool）")
    #expect(brew.warnings.isEmpty)
    #expect(brew.requiresManualStep)

    let brewMissingToken = AppUpdateHandoffPlanner.plan(for: .init(
        appName: "命令行应用",
        source: .homebrewCask,
        caskToken: "bad/token"
    ))
    #expect(brewMissingToken.handoff == .homebrewBrewUpgrade(token: nil))
    #expect(brewMissingToken.warnings == ["缺少 Homebrew cask token，升级前需确认对应 cask。"])
    #expect(brewMissingToken.handoff.title == "交给 Homebrew 升级")

    let unknownWebsite = AppUpdateHandoffPlanner.plan(for: .init(
        appName: "未知来源",
        source: .unknown,
        packageVerified: true,
        isVersionNewer: true,
        officialWebsiteURL: "https://example.com/app"
    ))
    #expect(unknownWebsite.handoff == .vendorWebsite)
    #expect(unknownWebsite.reasons.contains("应用来源未知，默认不直接安装更新。"))
    #expect(unknownWebsite.warnings.isEmpty)

    let unknownManual = AppUpdateHandoffPlanner.plan(for: .init(appName: "  ", source: .unknown))
    #expect(unknownManual.appName == "未命名应用")
    #expect(unknownManual.handoff == .manualReview("来源未知且无可用外部更新路径"))
    #expect(unknownManual.requiresManualStep)

    #expect(AppUpdateHandoffPlanner.validHTTPSURL("https://example.com/path?x=1") != nil)
    #expect(AppUpdateHandoffPlanner.validHTTPSURL("http://example.com") == nil)
    #expect(AppUpdateHandoffPlanner.validHTTPSURL("https://") == nil)
    #expect(AppUpdateHandoffPlanner.validHTTPSURL("https://example.com/a b") == nil)
    #expect(AppUpdateHandoffPlanner.validHTTPSURL(nil) == nil)
}

// MARK: - F032 命令行更新队列

@Test func commandLinePlannerQueuesSupportedToolsAndMarksRunningForClose() {
    let plan = CommandLineUpdatePlanner.makePlan([
        .init(id: "jq", kind: .homebrewFormula, installedVersion: "1.6", availableVersion: "1.7"),
        .init(id: "claude", kind: .aiCLI, installedVersion: "1.0", availableVersion: "1.1", isRunning: true),
        .init(id: "codex", kind: .aiCLI, installedVersion: "0.2", availableVersion: "0.2", isRunning: true),
        .init(id: "experimental", kind: .aiCLI, installedVersion: "0.1", availableVersion: "0.2", isSupported: false),
        .init(id: "  ", kind: .homebrewFormula, installedVersion: "1", availableVersion: "2"),
        .init(id: "jq", kind: .homebrewFormula, installedVersion: "1.6", availableVersion: "1.8")
    ])
    #expect(plan.queue.map(\.id) == ["jq", "claude"])
    #expect(plan.queue.map(\.position) == [1, 2])
    #expect(plan.queue.map(\.requiresCloseFirst) == [false, true])
    #expect(plan.queue.allSatisfy { $0.reason == nil })
    #expect(plan.queue[1].kind == .aiCLI)
    #expect(plan.queuedCount == 2)
    #expect(plan.skippedCount == 4)
    #expect(plan.requiresCloseNames == ["claude"])
    #expect(plan.skipped.map(\.reason) == [
        "已是最新版本",
        "不受支持的 AI CLI",
        "包名称为空",
        "重复条目"
    ])
    #expect(plan.skipped[2].name == "未命名包")
    #expect(CommandLineUpdatePlanner.Kind.homebrewFormula.title == "Homebrew formula")
    #expect(CommandLineUpdatePlanner.Kind.aiCLI.title == "AI CLI")
    #expect(CommandLineUpdatePlanner.note.contains("不执行"))
}

@Test func commandLinePlannerSkipsMissingVersionsDuplicatesAndUnsupportedTools() {
    let plan = CommandLineUpdatePlanner.makePlan([
        .init(id: "same", kind: .homebrewFormula, installedVersion: " 1.0 ", availableVersion: "1.0"),
        .init(id: "novers", kind: .homebrewFormula, installedVersion: "1.0", availableVersion: "   "),
        .init(id: " claude ", kind: .aiCLI, installedVersion: "1", availableVersion: "2"),
        .init(id: "claude", kind: .aiCLI, installedVersion: "1", availableVersion: "2")
    ])
    #expect(plan.queue.map(\.id) == ["claude"])
    #expect(plan.queue[0].position == 1)
    #expect(plan.queue[0].requiresCloseFirst == false)
    #expect(plan.skipped.map(\.reason) == ["已是最新版本", "无可用版本", "重复条目"])
    #expect(plan.requiresCloseNames.isEmpty)

    let empty = CommandLineUpdatePlanner.makePlan([])
    #expect(empty.queue.isEmpty)
    #expect(empty.skipped.isEmpty)
    #expect(empty.queuedCount == 0)
    #expect(empty.skippedCount == 0)
    #expect(empty.requiresCloseNames.isEmpty)
}

// MARK: - F033 批量更新追踪

@Test func batchUpdateTrackerHandlesProgressNeedsCloseAndRetry() {
    var state = BatchUpdateTracker.State(items: [
        .init(id: "a", title: "应用A", channel: "Mac App Store")
    ])
    accept(state.start("a"))
    accept(state.items[0].status == .running)
    accept(state.requireClose("a"))
    accept(state.items[0].status == .needsClose)
    accept(state.complete("a") == false)
    accept(state.report.needsCloseItems.map(\.id) == ["a"])
    accept(state.report.unfinishedItems.map(\.id) == ["a"])
    accept(state.report.settled == false)
    accept(state.start("a"))
    accept(state.complete("a"))
    accept(state.items[0].status == .completed)
    accept(state.fail("a", reason: "已完成后失败") == false)
    accept(state.report.completedItems.map(\.id) == ["a"])
    accept(state.report.failedItems.isEmpty)
    accept(state.report.unfinishedItems.isEmpty)
    accept(state.report.settled)
    accept(state.report.allCompleted)

    #expect(BatchUpdateTracker.Status.pending.title == "待更新")
    #expect(BatchUpdateTracker.Status.running.title == "更新中")
    #expect(BatchUpdateTracker.Status.needsClose.title == "需先退出")
    #expect(BatchUpdateTracker.Status.completed.title == "已完成")
    #expect(BatchUpdateTracker.Status.completed.detail == nil)
    #expect(BatchUpdateTracker.Status.completed.isTerminal)
    #expect(BatchUpdateTracker.Status.failed("超时").title == "失败")
    #expect(BatchUpdateTracker.Status.failed("超时").detail == "超时")
}

@Test func batchUpdateTrackerKeepsChannelFailuresIndependent() {
    var state = BatchUpdateTracker.State(items: [
        .init(id: "a", title: "公式A", channel: "Homebrew"),
        .init(id: "b", title: "商店B", channel: "Mac App Store"),
        .init(id: "c", title: "公式C", channel: "Homebrew")
    ])
    accept(state.start("a"))
    accept(state.fail("a", reason: " 网络超时 "))
    accept(state.items[0].status == .failed("网络超时"))
    accept(state.start("b"))
    accept(state.complete("b"))
    accept(state.skip("c", reason: " 已是最新版本 "))

    let report = state.report
    #expect(report.completedItems.map(\.id) == ["b"])
    #expect(report.failedItems.map(\.id) == ["a"])
    #expect(report.unfinishedItems.map(\.id) == ["a"])
    #expect(report.settled)
    #expect(report.allCompleted == false)
    #expect(report.channelSummaries.map(\.channel) == ["Homebrew", "Mac App Store"])
    #expect(report.channelSummaries[0] == .init(
        channel: "Homebrew", total: 2, completed: 0, failed: 1,
        skipped: 1, cancelled: 0, unfinished: 1
    ))
    #expect(report.channelSummaries[1] == .init(
        channel: "Mac App Store", total: 1, completed: 1, failed: 0,
        skipped: 0, cancelled: 0, unfinished: 0
    ))

    accept(state.retryFailed() == ["a"])
    accept(state.items[0].status == .pending)
    accept(state.report.channelSummaries[0].unfinished == 1)
    accept(state.report.channelSummaries[0].failed == 0)
    accept(state.start("a"))
    accept(state.complete("a"))
    accept(state.report.channelSummaries[0].completed == 1)
    accept(state.report.allCompleted == false)
}

@Test func batchUpdateTrackerRejectsInvalidTransitionsAndCancelsUnfinished() {
    var state = BatchUpdateTracker.State(items: [
        .init(id: "a", title: "A", channel: "Homebrew"),
        .init(id: "b", title: "B", channel: "Homebrew"),
        .init(id: "c", title: "C", channel: "AI CLI")
    ])
    accept(state.complete("a") == false)
    accept(state.fail("a", reason: "未运行") == false)
    accept(state.start("a"))
    accept(state.cancel("a") == false)
    accept(state.fail("a", reason: "   "))
    accept(state.items[0].status == .failed("失败"))
    accept(state.retry("a"))
    accept(state.items[0].status == .pending)
    accept(state.retry("a") == false)
    accept(state.start("a"))
    accept(state.requireClose("a"))
    accept(state.cancel("a"))
    accept(state.items[0].status == .cancelled)
    accept(state.retry("a"))
    accept(state.start("a"))
    accept(state.complete("a"))
    accept(state.skip("a", reason: "太晚") == false)
    accept(state.cancel("a") == false)
    accept(state.retry("a") == false)

    accept(state.skip("b", reason: "   "))
    accept(state.items[1].status == .skipped("跳过"))
    accept(state.retry("b") == false)
    accept(state.cancel("b") == false)

    accept(state.cancel("c"))
    accept(state.items[2].status == .cancelled)
    accept(state.retry("c"))
    accept(state.items[2].status == .pending)
    accept(state.requireClose("c"))
    accept(state.report.needsCloseItems.map(\.id) == ["c"])

    accept(state.start("missing") == false)
    accept(state.complete("missing") == false)
    accept(state.cancel("missing") == false)
    accept(state.retryFailed().isEmpty)

    accept(state.report.channelSummaries.map(\.channel) == ["Homebrew", "AI CLI"])
    accept(state.report.channelSummaries[0].completed == 1)
    accept(state.report.channelSummaries[1].unfinished == 1)
}
