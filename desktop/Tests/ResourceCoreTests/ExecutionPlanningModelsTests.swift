import Foundation
import Testing
@testable import ResourceCore

// F020 / F041 / F042 / F053 · 计划、报告与进程守卫模型。
// 全部只做内存计算与判定，不卸载应用、不删除数据、不发送进程信号、不执行维护任务。

// MARK: - F020 批量卸载与仅清理数据

@Test func uninstallBatchPlannerBuildsMixedConfirmedBatchWithoutRemovingClearDataApp() {
    let plan = UninstallBatchPlanner.makePlan([
        .init(
            name: "示例笔记",
            appPath: "/Applications/示例笔记.app",
            bundleID: "com.example.notes",
            mode: .removeAppAndSelectedData,
            dataTargets: [
                "Library/Caches/com.example.notes",
                "Library/Preferences/com.example.notes.plist"
            ],
            isConfirmed: true
        ),
        .init(
            name: "示例工具",
            appPath: "/Applications/示例工具.app/",
            bundleID: "com.example.tool",
            mode: .clearDataOnly,
            dataTargets: ["Library/Application Support/示例工具"],
            isConfirmed: true
        )
    ])
    #expect(plan.batchIssues.isEmpty)
    #expect(plan.items.count == 2)
    #expect(plan.items[0].appPath == "/Applications/示例笔记.app")
    #expect(plan.items[0].bundleID == "com.example.notes")
    #expect(plan.items[0].removesAppBundle)
    #expect(plan.items[0].dataTargets == [
        "Library/Caches/com.example.notes",
        "Library/Preferences/com.example.notes.plist"
    ])
    #expect(plan.items[0].isReady)
    #expect(plan.items[1].appPath == "/Applications/示例工具.app")
    #expect(plan.items[1].removesAppBundle == false)
    #expect(plan.items[1].dataTargets == ["Library/Application Support/示例工具"])
    #expect(plan.items[1].isReady)
    #expect(plan.removeAppCount == 1)
    #expect(plan.clearDataOnlyCount == 1)
    #expect(plan.readyCount == 2)
    #expect(plan.unconfirmedCount == 0)
    #expect(plan.dataTargetCount == 3)
    #expect(plan.canProceed)
    #expect(UninstallBatchPlanner.Mode.removeAppAndSelectedData.title == "卸载并清理所选数据")
    #expect(UninstallBatchPlanner.Mode.clearDataOnly.title == "仅清理数据（保留程序）")
    #expect(UninstallBatchPlanner.scopeNote.contains("逐项确认"))
    #expect(UninstallBatchPlanner.scopeNote.contains("不执行卸载"))
}

@Test func uninstallBatchPlannerRequiresConfirmationAndDataTargetsForClearDataOnly() {
    let plan = UninstallBatchPlanner.makePlan([
        .init(
            name: "示例A",
            appPath: "/Applications/示例A.app",
            mode: .removeAppAndSelectedData,
            isConfirmed: false
        ),
        .init(
            name: "示例B",
            appPath: "/Applications/示例B.app",
            mode: .clearDataOnly,
            dataTargets: [],
            isConfirmed: true
        )
    ])
    #expect(plan.items[0].removesAppBundle)
    #expect(plan.items[0].issues == [.unconfirmed("示例A")])
    #expect(plan.items[0].isReady == false)
    #expect(plan.items[1].removesAppBundle == false)
    #expect(plan.items[1].issues == [.clearDataOnlyNeedsDataTargets("示例B")])
    #expect(plan.items[1].isReady == false)
    #expect(plan.unconfirmedCount == 1)
    #expect(plan.readyCount == 0)
    #expect(plan.canProceed == false)
    #expect(plan.items[0].issues[0].message.contains("尚未逐项确认"))
}

@Test func uninstallBatchPlannerRejectsInvalidDuplicateAndUnsafeInputs() {
    let plan = UninstallBatchPlanner.makePlan([
        .init(name: "相对路径", appPath: "Applications/Test.app", mode: .removeAppAndSelectedData, isConfirmed: true),
        .init(name: "缺少扩展", appPath: "/Applications/NoExt", mode: .removeAppAndSelectedData, isConfirmed: true),
        .init(name: "原始应用", appPath: "/Applications/Dup.app", mode: .removeAppAndSelectedData, isConfirmed: true),
        .init(name: "重复应用", appPath: "/Applications/./Dup.app/", mode: .removeAppAndSelectedData, isConfirmed: true),
        .init(
            name: "非法目标",
            appPath: "/Applications/Target.app",
            mode: .clearDataOnly,
            dataTargets: [
                "",
                "../escape",
                "/Library/Caches",
                "Library/Caches/ok//bad",
                "Applications/Target.app"
            ],
            isConfirmed: true
        ),
        .init(
            name: "重复目标",
            appPath: "/Applications/重复.app",
            mode: .clearDataOnly,
            dataTargets: ["Library/Caches/x", "Library/Caches/x"],
            isConfirmed: true
        )
    ])
    #expect(plan.items[0].issues == [.invalidAppPath("相对路径")])
    #expect(plan.items[0].removesAppBundle == false)
    #expect(plan.items[1].issues == [.invalidAppPath("缺少扩展")])
    #expect(plan.items[2].isReady)
    #expect(plan.items[3].issues == [.duplicateApp("重复应用")])
    #expect(plan.items[3].removesAppBundle)

    let unsafeIssues = plan.items[4].issues
    #expect(unsafeIssues.contains(.invalidDataTarget("")))
    #expect(unsafeIssues.contains(.invalidDataTarget("../escape")))
    #expect(unsafeIssues.contains(.invalidDataTarget("/Library/Caches")))
    #expect(unsafeIssues.contains(.invalidDataTarget("Library/Caches/ok//bad")))
    #expect(unsafeIssues.contains(.unsafeDataTarget("Applications/Target.app")))
    #expect(unsafeIssues.contains(.clearDataOnlyNeedsDataTargets("非法目标")))
    #expect(plan.items[4].dataTargets.isEmpty)

    #expect(plan.items[5].issues == [.duplicateDataTargetInItem("Library/Caches/x")])
    #expect(plan.items[5].dataTargets == ["Library/Caches/x"])
    #expect(plan.canProceed == false)
}

@Test func uninstallBatchPlannerFlagsSharedTargetsAndEmptyBatch() {
    let empty = UninstallBatchPlanner.makePlan([])
    #expect(empty.items.isEmpty)
    #expect(empty.batchIssues == [.emptyBatch])
    #expect(empty.canProceed == false)
    #expect(empty.batchIssues[0].message.contains("尚未选择"))

    let shared = UninstallBatchPlanner.makePlan([
        .init(
            name: "应用A",
            appPath: "/Applications/A.app",
            bundleID: "com.example.a",
            mode: .removeAppAndSelectedData,
            dataTargets: ["Library/Caches/shared"],
            isConfirmed: true
        ),
        .init(
            name: "应用B",
            appPath: "/Applications/B.app",
            bundleID: "com.example.b",
            mode: .clearDataOnly,
            dataTargets: ["Library/Caches/shared"],
            isConfirmed: true
        )
    ])
    let expectedIssue = UninstallBatchPlanner.Issue.sharedDataTarget(
        target: "Library/Caches/shared",
        apps: ["应用A", "应用B"]
    )
    #expect(shared.items[0].issues.contains(expectedIssue))
    #expect(shared.items[1].issues.contains(expectedIssue))
    #expect(shared.items[0].isReady == false)
    #expect(shared.items[1].isReady == false)
    #expect(shared.readyCount == 0)
    #expect(shared.dataTargetCount == 2)
    #expect(shared.canProceed == false)
    #expect(shared.items[0].bundleID == "com.example.a")
    #expect(shared.items[1].bundleID == "com.example.b")
    #expect(expectedIssue.message.contains("人工拆分"))
}

// MARK: - F041 多选与移到废纸篓

@Test func cleanupSelectionPlannerBuildsMixedTrashAndPermanentPlan() {
    let plan = CleanupSelectionPlanner.makePlan([
        .init(name: "缓存", path: "Library/Caches/com.example/", confirmed: true),
        .init(
            name: "废纸篓截图",
            path: ".Trash/Screen.png",
            isInTrash: true,
            permanentDelete: true,
            permanentDeleteConfirmed: true
        ),
        .init(name: "废纸篓旧稿", path: ".Trash/old.txt", isInTrash: true, permanentDelete: false)
    ])
    #expect(plan.batchIssues.isEmpty)
    #expect(plan.items.map(\.action) == [
        .moveToTrash, .permanentDeleteInTrash, .keepInTrash
    ])
    #expect(plan.items.map(\.path) == [
        "Library/Caches/com.example", ".Trash/Screen.png", ".Trash/old.txt"
    ])
    #expect(plan.items.allSatisfy { $0.isReady })
    #expect(plan.moveToTrashCount == 1)
    #expect(plan.permanentDeleteCount == 1)
    #expect(plan.keepInTrashCount == 1)
    #expect(plan.readyCount == 3)
    #expect(plan.canProceed)
    #expect(CleanupSelectionPlanner.Action.moveToTrash.title == "移到废纸篓")
    #expect(CleanupSelectionPlanner.Action.permanentDeleteInTrash.title.contains("永久删除"))
    #expect(CleanupSelectionPlanner.scopeNote.contains("独立确认"))
    #expect(CleanupSelectionPlanner.scopeNote.contains("家目录不可作为目标"))
}

@Test func cleanupSelectionPlannerRejectsUnsafeAndTopLevelTargets() {
    let invalidPaths = [
        "", ".", "..", "/", "/System/Library", "Library/../etc",
        "~/Desktop/x", ".Trash/foo", "Library/Caches/foo"
    ]
    let requests: [CleanupSelectionPlanner.Request] = [
        .init(name: "空路径", path: "", confirmed: true),
        .init(name: "当前目录", path: ".", confirmed: true),
        .init(name: "上级目录", path: "..", confirmed: true),
        .init(name: "根目录", path: "/", confirmed: true),
        .init(name: "系统顶层", path: "/System/Library", confirmed: true),
        .init(name: "穿越", path: "Library/../etc", confirmed: true),
        .init(name: "符号主目录", path: "~/Desktop/x", confirmed: true),
        .init(name: "未标记废纸篓", path: ".Trash/foo", confirmed: true),
        .init(name: "错误废纸篓标记", path: "Library/Caches/foo", isInTrash: true, permanentDelete: true, permanentDeleteConfirmed: true)
    ]
    let plan = CleanupSelectionPlanner.makePlan(requests)
    for (index, item) in plan.items.enumerated() {
        #expect(item.issues.contains { issue in
            if case .invalidTarget = issue { return true }
            return false
        }, "index \(index) should be rejected")
        #expect(item.isReady == false)
    }
    #expect(plan.canProceed == false)
    #expect(plan.readyCount == 0)
    #expect(invalidPaths.count == requests.count)
}

@Test func cleanupSelectionPlannerRequiresSeparatePermanentConfirmationAndFlagsDuplicates() {
    let plan = CleanupSelectionPlanner.makePlan([
        .init(name: "普通", path: "Library/Caches/a", permanentDelete: true, confirmed: false),
        .init(name: "废纸篓", path: ".Trash/x", isInTrash: true, permanentDelete: true, confirmed: true, permanentDeleteConfirmed: false),
        .init(name: "重复一", path: "Library/Caches/dup", confirmed: true),
        .init(name: "重复二", path: "Library/Caches/dup", confirmed: true)
    ])
    #expect(plan.items[0].action == .moveToTrash)
    #expect(plan.items[0].issues.contains(.unconfirmed("普通")))
    #expect(plan.items[0].issues.contains(.permanentRequiresInTrash("普通")))
    #expect(plan.items[1].action == .permanentDeleteInTrash)
    #expect(plan.items[1].issues == [.permanentRequiresSeparateConfirmation("废纸篓")])
    #expect(plan.items[2].isReady)
    #expect(plan.items[3].issues == [.duplicateTarget("Library/Caches/dup")])
    #expect(plan.readyCount == 1)
    #expect(plan.canProceed == false)

    let empty = CleanupSelectionPlanner.makePlan([])
    #expect(empty.batchIssues == [.emptySelection])
    #expect(empty.canProceed == false)
    #expect(empty.batchIssues[0].message.contains("尚未选择"))
}

// MARK: - F042 维护任务结果报告

@Test func maintenanceReportGroupsOutcomesInFixedOrderAndCounts() {
    let results: [MaintenanceReport.TaskResult] = [
        .init(id: "ql", title: "重建快速查看缓存", group: .quickLookMemory, outcome: .completed),
        .init(id: "mem", title: "释放闲置物理内存", group: .quickLookMemory, outcome: .failed, detail: "内存压力正常"),
        .init(id: "spot", title: "重建 Spotlight 索引", group: .search, outcome: .skipped, detail: "未满足条件"),
        .init(id: "rules", title: "清理残留搜索规则", group: .search, outcome: .notNeeded),
        .init(id: "mail", title: "压缩邮件数据库", group: .database, outcome: .completed),
        .init(id: "maint", title: "执行系统例行维护", group: .systemMaintenance, outcome: .completed),
        .init(id: "prefs", title: "修复偏好配置", group: .systemMaintenance, outcome: .failed, detail: "解析失败")
    ]
    let report = MaintenanceReport.Report(results: results)
    #expect(MaintenanceReport.Group.allCases.map(\.title) == [
        "快速查看与内存", "搜索", "数据库", "系统维护"
    ])
    #expect(MaintenanceReport.Outcome.allCases.map(\.title) == ["完成", "跳过", "不需要", "失败"])
    #expect(report.groups.map(\.group) == MaintenanceReport.Group.allCases)
    #expect(report.groups.map(\.counts) == [
        .init(completed: 1, skipped: 0, notNeeded: 0, failed: 1),
        .init(completed: 0, skipped: 1, notNeeded: 1, failed: 0),
        .init(completed: 1, skipped: 0, notNeeded: 0, failed: 0),
        .init(completed: 1, skipped: 0, notNeeded: 0, failed: 1)
    ])
    #expect(report.groups.map(\.total) == [2, 2, 1, 2])
    #expect(report.totals == .init(completed: 3, skipped: 1, notNeeded: 1, failed: 2))
    #expect(report.totals.total == 7)
    #expect(report.results(in: .search).map(\.title) == ["重建 Spotlight 索引", "清理残留搜索规则"])
    #expect(report.results(in: .database).first?.detail == nil)
    #expect(report.results(in: .quickLookMemory).last?.detail == "内存压力正常")
}

@Test func maintenanceReportHandlesEmptyResultsAndCounts() {
    let empty = MaintenanceReport.Report()
    #expect(empty.results.isEmpty)
    #expect(empty.groups.count == 4)
    #expect(empty.groups.allSatisfy { $0.total == 0 })
    #expect(empty.totals == .init(completed: 0, skipped: 0, notNeeded: 0, failed: 0))
    #expect(empty.totals.total == 0)
    #expect(empty.results(in: .database).isEmpty)
    #expect(MaintenanceReport.Counts(completed: 2, skipped: 3, notNeeded: 4, failed: 1).total == 10)
}

// MARK: - F053 进程停止守卫

@Test func processGuardAllowsVerifiedUserProcessAndWarnsOnForceQuit() {
    let identity = ProcessTerminationGuard.ProcessIdentity(
        pid: 4242,
        startToken: 777,
        executablePath: "/Applications/Example.app/Contents/MacOS/Example"
    )
    let terminate = ProcessTerminationGuard.assess(observed: identity, current: identity, request: .terminate)
    #expect(terminate.allowed)
    #expect(terminate.reasons.isEmpty)
    #expect(terminate.warning == nil)

    let force = ProcessTerminationGuard.assess(observed: identity, current: identity, request: .forceQuit)
    #expect(force.allowed)
    #expect(force.reasons.isEmpty)
    #expect(force.warning == ProcessTerminationGuard.forceQuitWarning)
    #expect(force.warning?.contains("未保存") == true)
    #expect(ProcessTerminationGuard.Request.terminate.title == "请求停止")
    #expect(ProcessTerminationGuard.Request.forceQuit.title == "强制退出")
    #expect(ProcessTerminationGuard.isProtectedExecutable(path: identity.executablePath) == false)
}

@Test func processGuardBlocksProtectedServicesMissingAndChangedIdentity() {
    let user = ProcessTerminationGuard.ProcessIdentity(
        pid: 4242,
        startToken: 777,
        executablePath: "/Applications/Example.app/Contents/MacOS/Example"
    )
    let protectedFinder = ProcessTerminationGuard.ProcessIdentity(
        pid: 100,
        startToken: 5,
        executablePath: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"
    )
    let finder = ProcessTerminationGuard.assess(
        observed: protectedFinder, current: protectedFinder, request: .terminate
    )
    #expect(finder.allowed == false)
    #expect(finder.reasons == [.protectedSystemService("Finder")])
    #expect(finder.warning == nil)

    let protectedByName = ProcessTerminationGuard.ProcessIdentity(
        pid: 200,
        startToken: 6,
        executablePath: "/opt/custom/WindowServer"
    )
    let named = ProcessTerminationGuard.assess(
        observed: protectedByName, current: protectedByName, request: .forceQuit
    )
    #expect(named.allowed == false)
    #expect(named.reasons == [.protectedSystemService("WindowServer")])
    #expect(ProcessTerminationGuard.isProtectedExecutable(path: "/usr/libexec/helper"))

    let changedStart = ProcessTerminationGuard.ProcessIdentity(
        pid: 4242, startToken: 999, executablePath: user.executablePath
    )
    #expect(ProcessTerminationGuard.assess(observed: user, current: changedStart, request: .terminate).reasons == [.identityChanged])

    let changedPath = ProcessTerminationGuard.ProcessIdentity(
        pid: 4242, startToken: 777, executablePath: "/Applications/Other.app/Contents/MacOS/Other"
    )
    #expect(ProcessTerminationGuard.assess(observed: user, current: changedPath, request: .terminate).reasons == [.identityChanged])

    let changedPID = ProcessTerminationGuard.ProcessIdentity(
        pid: 4243, startToken: 777, executablePath: user.executablePath
    )
    #expect(ProcessTerminationGuard.assess(observed: user, current: changedPID, request: .terminate).reasons == [.identityChanged])

    let missing = ProcessTerminationGuard.assess(observed: user, current: nil, request: .terminate)
    #expect(missing.allowed == false)
    #expect(missing.reasons == [.processMissing])

    let invalid = ProcessTerminationGuard.ProcessIdentity(pid: 0, startToken: 0, executablePath: "relative/path")
    let invalidAssessment = ProcessTerminationGuard.assess(observed: invalid, current: invalid, request: .terminate)
    #expect(invalidAssessment.allowed == false)
    #expect(invalidAssessment.reasons == [.invalidIdentity])

    let invalidCurrent = ProcessTerminationGuard.ProcessIdentity(pid: 4242, startToken: 777, executablePath: "relative")
    #expect(ProcessTerminationGuard.assess(observed: user, current: invalidCurrent, request: .terminate).reasons == [.invalidIdentity])

    let becameProtected = ProcessTerminationGuard.ProcessIdentity(
        pid: 4242, startToken: 777, executablePath: "/usr/libexec/helper"
    )
    #expect(ProcessTerminationGuard.assess(observed: user, current: becameProtected, request: .terminate).reasons == [.protectedSystemService("helper")])

    #expect(ProcessTerminationGuard.BlockReason.identityChanged.message.contains("身份已变化"))
    #expect(ProcessTerminationGuard.BlockReason.protectedSystemService("Finder").message.contains("受保护"))
}
