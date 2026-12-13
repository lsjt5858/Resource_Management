import AppKit
import Foundation
import SwiftUI
import ResourceCore
@testable import ResourceManagement

private enum Failure: Error { case check(String) }
private func require(_ ok: Bool, _ reason: String) throws {
    guard ok else { throw Failure.check(reason) }
}

@main struct F039DashboardVerify {
    @MainActor static func main() {
        let app = NSApplication.shared
        _ = app.setActivationPolicy(.prohibited)
        Task {
            do { try await verify(); fflush(nil); exit(0) }
            catch { print("FAIL F039: \(error)"); fflush(nil); exit(1) }
        }
        // Drive the AppKit/SwiftUI update loop, without invoking the shipping app entry point.
        app.run()
    }

    @MainActor private static func verify() async throws {
        let run = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let shared = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let test = DiskDashboardVerification()
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        try require(app.activationPolicy() == .prohibited && !app.isActive, "activation prohibited")
        let prefs = CandidateExclusionPreferences(defaults: UserDefaults(suiteName: "f039.verify.\(UUID())")!)
        var dashboard = Dashboard(exclusionPreferences: prefs, initialPage: .disk)
        dashboard.diskVerification = test
        var latest: DashboardDiskPage?
        var issue: String?
        var seen: [String] = []
        test.onRender = { page, message in
            latest = page
            issue = message
            let state = page.capacitySummary.fileTotal
            if seen.last != state { seen.append(state) }
        }
        let frame = CGRect(x: 0, y: 0, width: 820, height: 620)
        let view = NSHostingView(rootView: dashboard.environment(\.locale, Locale(identifier: "zh_CN"))
            .frame(width: frame.width, height: frame.height))
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = view
        view.frame = frame

        enum Action { case pick(URL), refresh, cancel }
        func perform(_ action: Action) {
            guard let page = latest else { return }
            switch action {
            case .pick(let url): page.onPick(url)
            case .refresh: page.onRefresh()
            case .cancel: page.onStop()
            }
        }
        func wait(_ label: String, _ predicate: () -> Bool) async throws {
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(10)
            while !predicate() {
                view.layoutSubtreeIfNeeded()
                if clock.now >= deadline { throw Failure.check("timeout: \(label); states: \(seen); issue: \(issue ?? "-")") }
                try await Task.sleep(for: .milliseconds(25))
            }
        }
        func capture(_ name: String) async throws {
            try await Task.sleep(for: .milliseconds(150))
            window.displayIfNeeded()
            view.layoutSubtreeIfNeeded()
            try require(!window.isVisible && !app.isActive, "background only")
            guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw Failure.check("bitmap") }
            view.cacheDisplay(in: view.bounds, to: image)
            guard let png = image.representation(using: .png, properties: [:]) else { throw Failure.check("PNG") }
            try png.write(to: run.appendingPathComponent("\(name).png"), options: .withoutOverwriting)
            print("PASS \(name): \(latest?.capacitySummary.fileTotal ?? "-")")
        }
        func fixture(_ name: String) -> URL { run.appendingPathComponent("fixtures/\(name)", isDirectory: true) }
        func select(_ url: URL, state: String, bytes: Int64) async throws {
            perform(.pick(url))
            try await wait(state + " " + url.lastPathComponent) {
                latest?.busy == false && latest?.report?.path == url.path && latest?.report?.scan_status == state && latest?.report?.total_size == bytes
            }
        }

        try await wait("mounted dashboard") { latest != nil }
        try await select(shared, state: "complete", bytes: 163840)
        try require(latest?.report?.total_files == 4, "four file names with only two physical allocations")
        let summary = latest!.capacitySummary
        try require(summary.systemUsed.hasPrefix("系统已用（文件系统统计）：") && !summary.systemUsed.contains("未能读取"), "selected filesystem read")
        try require(summary.fileTotal.contains("占用估算"), "scope: allocated-byte estimate, not system used")
        try require(["APFS 共享块", "隐藏", "权限", "不等于系统已用或可释放空间"].allSatisfy(summary.explanation.contains), "APFS accounting explanation")
        try await capture("01-apfs-shared")

        let positive = fixture("partial-positive")
        try await select(positive, state: "partial", bytes: 49152)
        try require(latest!.report?.entries?.contains { $0.name == ".hidden.bin" && $0.size == 16384 } == true, "readable dot file is included")
        try require(latest!.report?.entries?.contains { $0.name == "locked" && $0.scan_status == "unavailable" } == true, "inaccessible child stays unknown")
        try require(latest!.capacitySummary.fileTotal == "文件合计：至少 \(49152.formatted()) B（部分）", "exact lower bound")
        try await capture("02-positive-lower-bound")
        try await select(fixture("partial-zero"), state: "partial", bytes: 0)
        try require(latest!.capacitySummary.fileTotal == "文件合计：扫描不完整，大小未核实", "no invented 0 B")
        try await capture("03-unknown-lower-bound")
        try await select(fixture("true-zero"), state: "complete", bytes: 0)
        try require(latest!.capacitySummary.fileTotal == "文件合计：0 B（占用估算）", "complete zero")
        try await capture("04-complete-zero")

        let recovery = fixture("recovery")
        let control = run.appendingPathComponent("gate", isDirectory: true)
        func gate(_ name: String) -> URL { control.appendingPathComponent(name) }
        try Data().write(to: gate("hold-first"), options: .withoutOverwriting)
        perform(.pick(recovery))
        try await wait("first scan measuring") { latest?.busy == true && latest?.report == nil && FileManager.default.fileExists(atPath: gate("ready-first").path) }
        try require(latest!.capacitySummary.fileTotal == "文件合计：正在测量", "first scan waiting")
        try await capture("05-first-measurement")
        try Data().write(to: gate("release-first"), options: .withoutOverwriting)
        try await wait("first scan complete") { latest?.busy == false && latest?.report?.total_size == 8192 }

        let oldRevision = latest!.report!.total_size
        try Data(repeating: 0x5a, count: 8192).write(to: recovery.appendingPathComponent("second.bin"), options: .withoutOverwriting)
        try Data().write(to: gate("hold-cancel"), options: .withoutOverwriting)
        perform(.refresh)
        try await wait("real Go produced second report before releasing it") { latest?.busy == true && FileManager.default.fileExists(atPath: gate("ready-cancel").path) }
        try require(latest!.report?.total_size == oldRevision && latest!.capacitySummary.fileTotal.contains("下方为上次报告"), "refresh retains old report labelled")
        try await capture("06-refreshing")
        let pid = try Int32(String(contentsOf: gate("ready-cancel"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))
        try require(pid != nil && kill(pid!, 0) == 0, "gated child is alive before cancellation")
        perform(.cancel)
        try await wait("cancelled and worker reaped") { latest?.busy == false && latest?.capacitySummary.fileTotal.contains("测量已取消") == true && kill(pid!, 0) == -1 && errno == ESRCH }
        try Data().write(to: gate("release-cancel"), options: .withoutOverwriting)
        try require(latest!.report?.total_size == oldRevision && latest!.capacitySummary.fileTotal.contains("上次报告"), "cancel retains previous report")
        try await capture("07-cancelled")
        try require(latest!.report?.total_size == oldRevision, "obsolete completed JSON was never published")

        try require(chmod(recovery.path, 0) == 0, "deny fixture reads")
        perform(.refresh)
        try await wait("permission failure after refresh") { latest?.busy == false && issue?.contains("退出码 1") == true }
        try require(latest!.report?.total_size == oldRevision && latest!.capacitySummary.fileTotal == "文件合计：无法读取目录（下方为上次报告）", "failed refresh retains report and is not zero")
        try await capture("08-failed-refresh")
        try require(chmod(recovery.path, 0o700) == 0, "restore only the fixture's access")
        perform(.refresh)
        try await wait("retry succeeds") { latest?.busy == false && latest?.report?.total_size == 16384 && issue == nil }
        try require(latest!.growth == nil, "failed and cancelled scans break the growth baseline")
        try await capture("09-retry-succeeded")

        let unavailable = fixture("unavailable")
        perform(.pick(unavailable))
        try await wait("unavailable first request") { latest?.busy == false && latest?.directory == unavailable && issue?.contains("退出码 1") == true }
        try require(latest!.report == nil && latest!.capacitySummary.fileTotal == "文件合计：无法读取目录", "root failure distinct from partial and true empty")
        try await capture("10-first-read-failed")
        try require(chmod(unavailable.path, 0o700) == 0, "restore only the fixture's access")
        perform(.refresh)
        try await wait("first failure retry succeeds") { latest?.busy == false && latest?.report?.path == unavailable.path && latest?.report?.scan_status == "complete" && issue == nil }
        try await capture("11-first-read-retry")

        let growth = fixture("growth")
        let child = growth.appendingPathComponent("Build", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        let builds = child.appendingPathComponent("object.bin")
        let sibling = growth.appendingPathComponent("direct.bin")
        try Data(repeating: 0x4a, count: 8192).write(to: builds)
        try Data(repeating: 0x5b, count: 32768).write(to: sibling)
        try await select(growth, state: "complete", bytes: 40960)
        try require(latest!.growth == nil, "changing directories starts a fresh comparison baseline")
        try Data(repeating: 0x6c, count: 32768).write(to: builds, options: .atomic)
        try Data(repeating: 0x3d, count: 8192).write(to: sibling, options: .atomic)
        perform(.refresh)
        try await wait("F038 growth has both directions") {
            latest?.busy == false && latest?.growth?.directComparison?.increasingCount == 1
                && latest?.growth?.directComparison?.decreasingCount == 1
        }
        let changes = latest!.growth?.directComparison
        try require(latest!.growth?.total == .unchanged &&
                    changes?.comparableCount == 2 &&
                    changes?.increases.first?.bytes == 24576 &&
                    changes?.decreases.first?.bytes == 24576,
                    "unchanged directory total can contain a growing directory and a shrinking file")
        print("PASS F038: mounted Dashboard compared two real Go reports: unchanged total, +24576 B folder, −24576 B file")
        try Data((seen.joined(separator: "\n") + "\n").utf8).write(to: run.appendingPathComponent("dashboard-states.txt"), options: .withoutOverwriting)
        window.contentView = nil
        print("PASS F039: real Go JSON → ReadOnlyCLI → mounted Dashboard, native offscreen, no app activation")
    }
}
