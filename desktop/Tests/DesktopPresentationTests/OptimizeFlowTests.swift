import AppKit
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

private actor OptimizeGate {
    private var continuation: CheckedContinuation<Void, Never>?
    var isWaiting: Bool { continuation != nil }
    func hold() async { await withCheckedContinuation { continuation = $0 } }
    func release() { continuation?.resume(); continuation = nil }
}

@MainActor @Suite struct OptimizeFlowTests {
    @Test func openingOptimizeTabNeverRequestsAnInspection() async throws {
        _ = NSApplication.shared
        var requestedPlans = 0
        let flow = OptimizeFlow(steps: { requestedPlans += 1; return [.quickLook] }) { _, _ in .init(.ready, "可刷新") }

        // Mount the live page twice (not a preview). Navigation must not even
        // discover the list of steps, including after a previous visit.
        for visit in 1...2 {
            let rect = CGRect(x: 0, y: 0, width: 900, height: 620)
            let page = OptimizeCommandPage(preview: false, flow: flow)
                .frame(width: rect.width, height: rect.height)
            let view = NSHostingView(rootView: page)
            let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = view
            view.frame = rect; view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            #expect(flow.screen == .landing, "visit \(visit) should only open the landing page")
            #expect(requestedPlans == 0 && flow.rows.isEmpty)
            #expect(!window.isVisible)
            window.contentView = nil
        }
    }

    @Test func maintenanceNeedsACompletedInspectionWithReadyItems() async throws {
        var plan: [OptimizeStep] = [.quickLook]
        let flow = OptimizeFlow(steps: { plan }) { step, mode in
            if mode == .maintain {
                #expect(step == .quickLook, "Only explicitly reviewed, ready items may run")
                return .init(.done, "已完成")
            }
            return step == .quickLook ? .init(.ready, "可刷新") : .init(.review, "待复核")
        }
        let onLanding = flow.start(.maintain)
        #expect(onLanding == nil)
        await onLanding?.value

        let cancelled = try #require(flow.start(.inspect))
        flow.stop(); await cancelled.value
        let afterCancel = flow.start(.maintain)
        #expect(afterCancel == nil)
        await afterCancel?.value

        plan = [.commands]
        await flow.start(.inspect)?.value
        let nothingReady = flow.start(.maintain)
        #expect(nothingReady == nil)
        await nothingReady?.value

        plan = [.quickLook, .commands]
        await flow.start(.inspect)?.value
        #expect(flow.rows.count == 2 && flow.completed.isEmpty)
        plan.append(.thumbnails) // A newly discovered item wasn't part of the reviewed result.
        let confirmed = try #require(flow.start(.maintain))
        await confirmed.value
        #expect(flow.completed.map(\.step) == [.quickLook] && flow.rows.count == 2)
        #expect(flow.skipped.map(\.step) == [.commands])
    }

    @Test func optimizeRunsRealStepsAndReturnsFromTheGroupedReport() async throws {
        let gate = OptimizeGate()
        let plan = OptimizeStep.plan(hasPeriodic: false)
        let flow = OptimizeFlow(steps: { plan }) { step, mode in
            if mode == .inspect {
                if step.repair || step == .quickLook || step == .thumbnails { return .init(.ready, "可刷新") }
                return step == .commands ? .init(.review, "2 个命令链接待复核") : .init(.skipped, "系统状态正常")
            }
            if step == .thumbnails { await gate.hold() }
            if step.repair { return .init(.done, "已刷新") }
            return .init(.done, "已完成")
        }
        flow.enter(preview: true)
        #expect(flow.screen == .landing && flow.rows.isEmpty)
        let dir = ProcessInfo.processInfo.environment["RESOURCE_OPTIMIZE_IMAGES"]
        try await render(flow, "optimize", dir)
        await flow.start(.inspect)?.value
        #expect(flow.canRequestMaintenance && flow.completed.isEmpty)
        let job = try #require(flow.start(.maintain))
        let limit = ContinuousClock.now + .seconds(3)
        while !(await gate.isWaiting), ContinuousClock.now < limit { await Task.yield() }
        try #require(await gate.isWaiting)
        #expect(flow.screen == .running && flow.current == .thumbnails && flow.rows.count == 5)
        #expect(flow.start(.inspect) == nil)
        try await render(flow, "optimize-running", dir)
        await gate.release(); await job.value
        #expect(flow.screen == .summary && flow.completed.map(\.id) == [.quickLook, .thumbnails])
        #expect(flow.repairs.count == 4 && flow.skipped.count == 15 && flow.rows.count == 21)
        #expect(flow.skipped.contains { $0.id == .commands && $0.observation.reason.contains("2") })
        try await render(flow, "optimize-summary", dir)
        flow.details(); #expect(flow.screen == .details && flow.coversNavigation)
        try await render(flow, "optimize-details", dir)
        flow.tools(); flow.closeTools(); #expect(flow.screen == .details)
        flow.closeDetails(); #expect(flow.screen == .summary)
        flow.rest(); #expect(flow.screen == .landing)
    }

    @Test func optimizeReadOnlyInspectionCannotCountCandidatesAsMaintained() async throws {
        let flow = OptimizeFlow(steps: { [.input,.quickLook,.commands,.databases,.images] }) { step, mode in
            #expect(mode == .inspect)
            switch step {
            case .input, .quickLook: return .init(.ready, "可刷新")
            case .commands: return .init(.review, "2 条命令待复核")
            case .images: throw CocoaError(.fileReadNoPermission)
            default: return .init(.skipped, "系统状态正常")
            }
        }
        flow.enter(preview: false)
        #expect(flow.screen == .landing && flow.plan.isEmpty)
        let inspection = try #require(flow.start(.inspect))
        await inspection.value
        #expect(flow.screen == .summary && flow.completed.isEmpty && flow.available.count == 1)
        #expect(flow.skipped.count == 3 && flow.rows.last?.observation.state == .unavailable)
        flow.details(); flow.closeDetails()
        #expect(flow.rows.count == 5 && flow.screen == .summary)
        flow.enter(preview: false)
        #expect(flow.screen == .landing && flow.rows.isEmpty && !flow.canRequestMaintenance)
    }

    @Test func stoppedOptimizationCannotReplaceANewerInspectionOrLoseAFinishedAction() async throws {
        let gate = OptimizeGate()
        let flow = OptimizeFlow(steps: { [.quickLook,.thumbnails,.memory] }) { step, mode in
            if step == .quickLook && mode == .maintain { await gate.hold() }
            return .init(mode == .maintain ? .done : .ready, "已核实")
        }
        await flow.start(.inspect)?.value
        let first = try #require(flow.start(.maintain))
        let limit = ContinuousClock.now + .seconds(3)
        while !(await gate.isWaiting), ContinuousClock.now < limit { await Task.yield() }
        try #require(await gate.isWaiting)
        flow.stop(); #expect(flow.stopping)
        await gate.release(); await first.value
        #expect(flow.interrupted && flow.completed.map(\.id) == [.quickLook])
        let old = try #require(flow.start(.inspect)); flow.stop()
        let replacement = try #require(flow.start(.inspect))
        await replacement.value; await old.value
        #expect(flow.rows.count == 3 && flow.completed.isEmpty && !flow.interrupted)
    }

    @Test func maintenancePlanAndExclusionsNeverWidenRefreshCommands() throws {
        #expect(OptimizeStep.plan(hasPeriodic: true).count == 22)
        #expect(!OptimizeStep.plan(hasPeriodic: false).contains(.periodic))
        let actions = OptimizeStep.allCases.compactMap { OptimizeLocalPass.refreshCommand($0, uid: 501) }
        #expect(actions.count == 6)
        #expect(actions.allSatisfy { $0.0 == "/usr/bin/qlmanage" || ($0.0 == "/bin/launchctl" && $0.1.last?.hasPrefix("gui/501/com.apple.") == true) })
        #expect(OptimizeLocalPass.freePercentage("System-wide memory free percentage: 40%") == 40)
        #expect(OptimizeLocalPass.freePercentage("unknown") == nil)
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = home.appendingPathComponent(".config/mole"); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = dir.appendingPathComponent("whitelist_optimize")
        try Data("cache_refresh\n".utf8).write(to: dir.appendingPathComponent("whitelist_checks"))
        #expect(try OptimizeLocalPass.excludedSteps(home: home) == ["cache_refresh"])
        try Data().write(to: file)
        #expect(try OptimizeLocalPass.excludedSteps(home: home).isEmpty)
        try Data("# comment\n  cache_refresh\n".utf8).write(to: file)
        #expect(try OptimizeLocalPass.excludedSteps(home: home) == [OptimizeStep.quickLook.exclusion])
        try Data([0xff]).write(to: file)
        #expect(throws: (any Error).self) { try OptimizeLocalPass.excludedSteps(home: home) }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RESOURCE_OPTIMIZE_LIVE"] == "1"))
    func liveOptimizationInspectsLocalMachineWithoutApplyingActions() async throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        let realHome = try #require(getpwuid(getuid())).pointee.pw_dir
        try #require(home.path == String(cString: realHome!), "真机口径拒绝隔离 HOME")
        let flow = OptimizeFlow()
        let job = try #require(flow.start(.inspect))
        await job.value
        #expect(flow.screen == .summary && flow.rows.map(\.step) == OptimizeStep.localPlan)
        #expect(flow.completed.isEmpty && flow.rows.allSatisfy { $0.observation.state != .done })
        print("Local inspection: \(flow.rows.count) tasks; \(flow.rows.filter { $0.observation.state == .ready }.count) refreshable; \(flow.rows.filter { $0.observation.state == .review }.count) for review; \(flow.rows.filter { $0.observation.state == .unavailable }.count) unavailable; \(flow.rows.filter { $0.observation.state == .skipped }.count) skipped; 0 actions applied")
    }

    private func render(_ flow: OptimizeFlow, _ name: String, _ dir: String?) async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let defaults = try #require(UserDefaults(suiteName: "ResourceManagement.Optimize.\(UUID())"))
        let frame = CGRect(x: 0, y: 0, width: 1200, height: 768)
        let root = Dashboard(exclusionPreferences: .init(defaults: defaults), initialPage: .optimize, preview: true, optimizeFlow: flow)
        let view = NSHostingView(rootView: root.defaultAppStorage(defaults).environment(\.locale, Locale(identifier: "zh_CN"))
            .preferredColorScheme(.dark).frame(width: frame.width, height: frame.height))
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: .darkAqua); window.contentView = view
        defer { window.contentView = nil }
        view.frame = frame; view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        view.layoutSubtreeIfNeeded(); window.displayIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: frame))
        view.cacheDisplay(in: frame, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        #expect(!window.isVisible && png.count > 20_000)
        if let dir { try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png")) }
        if name == "optimize-summary" {
            try #require(press("optimize.review", in: view))
            try await Task.sleep(for: .milliseconds(100)); view.layoutSubtreeIfNeeded()
            #expect(flow.screen == .details)
            try #require(press("optimize.details.close", in: view))
            #expect(flow.screen == .summary)
        }
    }

    // Exercise the buttons on the mounted native page, without activating a real window.
    private func press(_ id: String, in root: NSView) -> Bool {
        var pending = [root]
        while let view = pending.popLast() {
            if let button = view as? NSButton, button.identifier?.rawValue == id, button.isEnabled {
                button.performClick(nil); return true
            }
            pending.append(contentsOf: view.subviews)
        }
        return false
    }
}
