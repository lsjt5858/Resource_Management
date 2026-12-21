import AppKit
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@Suite struct DesktopPresentationTests {
    @Test func navigationAndReferenceCoverageAreDistinctFromBusinessProgress() {
        #expect(DesktopPage.primaryTabs == [.clean, .apps, .optimize, .disk, .status])
        #expect(DesktopPage.softwareTabs == [.apps, .updates, .startup])
        #expect(DesktopPage.settingsTabs == [.preferencesGeneral, .preferencesTools, .preferencesMenu])
        #expect(DesktopPage.networkTabs == [.network, .speed])
        #expect(DesktopPage.allCases.allSatisfy { DesktopPage.primaryTabs.contains($0.primary) })
        #expect(Set(DesktopPage.allCases.filter { $0.referenceImage == nil }) == [.updates, .startup, .ai, .speed, .tools, .diagnostics, .about])
        #expect(Set(DesktopPage.allCases.filter(\.isPlaceholder)) == [.optimize, .preferencesTools, .speed])
    }

    @MainActor @Test func mainMenuKeepsStableOrderAndWiresQuickActions() {
        let entries = MainMenuDropdown.entries
        let groupHeads = entries.filter(\.dividerBefore).map(\.id)
        #expect(entries.map(\.id) == [
            "keepAwake", "cleanScreen", "externalDisplay", "fanCooling", "hideDesktop",
            "network", "ai", "diagnostics", "settings", "appUpdate", "about"
        ])
        #expect(Set(entries.map(\.id)).count == entries.count)
        #expect(groupHeads == ["network", "settings"])
        #expect(entries.compactMap(\.route) == [.network, .ai, .diagnostics, .preferencesGeneral, .updates, .about])
        #expect(entries.compactMap(\.quickAction) == [.keepAwake, .cleanScreen, .externalDisplay, .fanCooling, .hideDesktop])
        #expect(entries.allSatisfy { $0.isAvailable })
        #expect(MainMenuDropdown.enabledIDs == entries.map(\.id))
        let tools = SettingsAuxiliaryView.toolsSections.flatMap(\.rows).first { $0.title == "系统工具" }
        var routed: DesktopPage?
        tools?.performNavigation { routed = $0 }
        #expect(routed == .tools)
    }

    struct Record: Codable {
        let id, title: String
        let reference: String?
        let width, height: Int
    }

    // This is an opt-in, local, manual artifact export. Never run the application
    // scene or its delegate. Every window stays unordered and the process cannot
    // activate. Use a fresh output folder; never replace someone else's files.
    @MainActor @Test func renderNativePagesOffscreen() async throws {
        guard let path = ProcessInfo.processInfo.environment["RESOURCE_PREVIEW_DIR"] else { return }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        guard path.hasPrefix("/"), try FileManager.default.contentsOfDirectory(atPath: path).isEmpty else {
            throw CocoaError(.fileWriteFileExists)
        }
        let app = NSApplication.shared
        // An XCTest process may already be prohibited; setting the same policy
        // is then a no-op and AppKit can return false. Verify the resulting state.
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        try #require(app.activationPolicy() == .prohibited && !app.isActive)
        let defaults = try #require(UserDefaults(suiteName: "ResourceManagement.Preview.\(UUID())"))
        let preferences = CandidateExclusionPreferences(defaults: defaults)
        var pages = [Record]()

        func render<V: View>(_ content: V, _ id: String, _ title: String, reference: String? = nil,
                             size: CGSize = CGSize(width: 1000, height: 676)) async throws {
            let view = NSHostingView(rootView: content.defaultAppStorage(defaults)
                .environment(\.locale, Locale(identifier: "zh_CN"))
                .environment(\.colorScheme, .dark).frame(width: size.width, height: size.height)
                .background(Color(nsColor: .windowBackgroundColor)))
            let frame = CGRect(origin: .zero, size: size)
            let host = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            host.isReleasedWhenClosed = false
            host.appearance = NSAppearance(named: .darkAqua)
            host.contentView = view
            view.frame = frame
            view.layoutSubtreeIfNeeded()
            // Let SwiftUI reconcile Tables, Forms and other AppKit-backed controls.
            try await Task.sleep(for: .milliseconds(100))
            host.displayIfNeeded(); view.layoutSubtreeIfNeeded()
            try #require(!host.isVisible && !NSApp.isActive)
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let png = try #require(rep.representation(using: .png, properties: [:]))
            try png.write(to: dir.appendingPathComponent(id + ".png"), options: .withoutOverwriting)
            pages.append(Record(id: id, title: title, reference: reference, width: rep.pixelsWide, height: rep.pixelsHigh))
            host.contentView = nil
        }
        for page in DesktopPage.allCases {
            let view = Dashboard(exclusionPreferences: preferences, initialPage: page, preview: true)
            let height: CGFloat = DesktopPage.settingsTabs.contains(page) ? 1200 : page == .menuPanel ? 910 : 676
            try await render(view, page.rawValue, page.title, reference: page.referenceImage, size: CGSize(width: 1000, height: height))
        }

        let appsPreview = Dashboard(exclusionPreferences: preferences, initialPage: .apps, preview: true,
                                    softwareScenario: .result)
        try await render(appsPreview, "apps-result", "已装软件 · 应用清单")
        try await render(appsPreview, "apps-compact", "已装软件 · 最小窗口", size: CGSize(width: 820, height: 530))
        for page in [DesktopPage.clean, .optimize, .disk] {
            try await render(Dashboard(exclusionPreferences: preferences, initialPage: page, preview: true),
                             page.rawValue + "-compact", page.title + " · 最小窗口", size: CGSize(width: 820, height: 530))
        }
        try await render(Dashboard(exclusionPreferences: preferences, initialPage: .apps, preview: true,
                                   previewSizeFilter: .unknown, softwareScenario: .result), "appsFiltered", "已装软件 · 容量未知筛选")
        for scenario in [SoftwarePreviewScenario.result, .empty, .failure] {
            for page in [DesktopPage.startup, .updates] {
                let title: String
                switch (page, scenario) {
                case (.startup, .result): title = "启动项 · 配置结果"
                case (.startup, .empty): title = "启动项 · 空清单"
                case (.startup, .failure): title = "启动项 · 读取失败"
                case (.updates, .result): title = "软件更新 · 有更新"
                case (.updates, .empty): title = "软件更新 · 无更高版本"
                default: title = "软件更新 · 渠道不可用"
                }
                let view = Dashboard(exclusionPreferences: preferences, initialPage: page, preview: true, softwareScenario: scenario)
                try await render(view, page.rawValue + "-" + scenario.rawValue, title)
            }
        }
        try await render(Dashboard(exclusionPreferences: preferences, initialPage: .updates, preview: true,
                                   softwareScenario: .result, previewUpdateIgnored: true), "updatesIgnored", "软件更新 · 已忽略当前版本")
        let memoryCases = [
            ("statusMemoryZero", "状态 · 已核验零交换与零压缩", #"{"memory":{"used_percent":34,"swap_available":true,"swap_used":0,"swap_total":0,"pressure":"normal","compressed_bytes":0,"compression_status":"ok"}}"#),
            ("statusMemoryUnknown", "状态 · 压力及交换未知", #"{"memory":{"used_percent":34,"swap_used":0,"swap_total":0}}"#),
        ]
        for (id, title, json) in memoryCases {
            let sample = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
            try await render(Dashboard(exclusionPreferences: preferences, initialPage: .status, preview: true,
                                       previewSnapshot: sample), id, title)
        }
        let compressionError = try JSONDecoder().decode(Snapshot.self, from: Data(#"{"memory":{"used_percent":34,"compression_status":"overflow"}}"#.utf8))
        try await render(Dashboard(exclusionPreferences: preferences, initialPage: .status, preview: true,
                                   previewSnapshot: compressionError), "statusCompressionError", "状态 · 压缩占用溢出")
        let scoreSample = try JSONDecoder().decode(Snapshot.self, from: Data(#"{"health_score":44,"health_score_msg":"Needs Attention: Disk SMART Failing","cpu":{"usage":71},"memory":{"used_percent":66,"compressed_bytes":402653184,"compression_status":"ok"},"health_explanation":{"score":44,"message":"Needs Attention: Disk SMART Failing","factors":[{"kind":"cpu","state":"available","deduction":9,"severity":"warn"},{"kind":"memory","state":"available","deduction":0,"severity":"ok"},{"kind":"thermal","state":"unavailable","deduction":0,"severity":"unknown"},{"kind":"disk_smart","state":"available","deduction":0,"severity":"danger","issue":"Disk SMART Failing"}],"caps":[{"kind":"smart_failing","bound":44,"applied":true,"reason":"Disk SMART Failing"}]}}"#.utf8))
        try #require(scoreSample.healthBreakdown.state == .ready)
        try await render(Dashboard(exclusionPreferences: preferences, initialPage: .status, preview: true,
                                   previewSnapshot: scoreSample, previewHealthExpanded: true),
                         "statusHealthExplanation", "状态 · 健康评分依据", size: CGSize(width: 1000, height: 900))
        // The status cards use the production views, with intentionally synthetic payloads.
        let statusCases = [
            ("statusCPUEstimated", "状态 · 分核估算与逻辑核心分组", #"{"cpu":{"usage":47,"logical_cpu":8,"per_core":[47,47,47,47,47,47,47,47],"per_core_estimated":true,"p_core_count":4,"e_core_count":4}}"#),
            ("statusAccessories", "状态 · 配件整机与各分量电量", #"{"bluetooth":[{"name":"示例耳机","connected":true,"battery":"68%, Main 61%, Left 0%, Right 72%, Case 40%"},{"name":"示例键盘","connected":false,"battery":""}]}"#),
            ("statusAccessoriesEmpty", "状态 · 配件清单为空", #"{"bluetooth":[{"name":"No devices","connected":false,"battery":""}]}"#),
            ("statusProcessStale", "状态 · CPU 进程榜与旧样本", #"{"process_collected_at":"2026-12-10T12:00:00Z","process_stale":true,"top_processes":[{"name":"Sample Renderer","pid":240,"ppid":1,"cpu":115,"memory":1.5,"memory_bytes":536870912},{"name":"Sample Worker","pid":302,"ppid":1,"cpu":9.5}]}"#),
            ("statusProcessEmpty", "状态 · CPU 进程空榜", #"{"process_stale":false,"top_processes":[]}"#)
        ]
        for (id, title, json) in statusCases {
            let sample = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
            try await render(Dashboard(exclusionPreferences: preferences, initialPage: .status, preview: true,
                                       previewSnapshot: sample), id, title, size: CGSize(width: 1000, height: 960))
        }
        let overviewSample = try JSONDecoder().decode(Snapshot.self, from: Data(#"""
            {"health_score":92,"health_score_msg":"示例：状态良好",
             "cpu":{"usage":14.8,"logical_cpu":8,"per_core":[7,22,9,18,13,32,10,7.4],"load1":1.34,"load5":1.12,"load15":0.74},
             "gpu":[{"name":"样例 GPU","usage":18.6,"core_count":12}],
             "memory":{"total":17179869184,"used":6871947674,"used_percent":40,"pressure":"normal"},
             "batteries":[{"percent":81,"status":"Discharging","health":"Normal","cycle_count":62,"capacity":97}],
             "disks":[{"mount":"/","device":"sample","total":500000000000,"used":180000000000,"used_percent":36,"free":320000000000,"available":320000000000}],
             "process_collected_at":"2026-01-02T03:04:56Z","process_stale":false,
             "top_processes":[{"name":"示例渲染器","pid":240,"ppid":1,"cpu":36.1,"memory_bytes":536870912},{"name":"示例编辑器","pid":302,"ppid":1,"cpu":12.7,"memory_bytes":268435456},{"name":"示例服务","pid":640,"ppid":1,"cpu":4.5,"memory_bytes":67108864}]}
            """#.utf8))
        let statusOverview = Dashboard(exclusionPreferences: preferences, initialPage: .status, preview: true,
                                       previewSnapshot: overviewSample)
        try await render(statusOverview, "statusOverview", "状态 · 仪表盘与进程表", size: CGSize(width: 1000, height: 780))
        try await render(statusOverview, "status-compact", "状态 · 最小窗口", size: CGSize(width: 820, height: 530))
        let alertSample = try JSONDecoder().decode(Snapshot.self, from: Data(#"""
            {"disks":[{"mount":"/","device":"sample","total":250000000000,"used":232000000000,"used_percent":92.8}],
             "bluetooth":[{"name":"示例耳机","connected":true,"battery":"55%, Left 0%, Right 70%, Case 19%"}]}
            """#.utf8))
        try await render(Dashboard(exclusionPreferences: preferences, initialPage: .status, preview: true,
                                   previewSnapshot: alertSample), "statusAlerts", "状态 · 空间与配件提醒")
        let networkSample = try JSONDecoder().decode(Snapshot.self, from: Data(#"""
            {"collected_at":"2026-01-02T03:04:56Z","network":[{"name":"sample-tunnel"},{"name":"sample-carrier"}],
             "network_history":{"rx_history":[0.5],"tx_history":[2.5]}}
            """#.utf8))
        try await render(Dashboard(exclusionPreferences: preferences, initialPage: .network, preview: true,
                                   previewSnapshot: networkSample), "networkTotals", "网络 · 快照汇总速率")
        let panelSample = try JSONDecoder().decode(Snapshot.self, from: Data(#"""
            {"health_score":88,"cpu":{"usage":24.5},"memory":{"used_percent":62},
             "disks":[{"mount":"/","device":"sample","total":100000000000,"used":35000000000,"used_percent":35}]}
            """#.utf8))
        let customization = MenuPanelCustomization(isEnabled: true, layout: .grid,
                                                  indicators: [.cpu, .memory, .startupVolume, .health])
        defaults.set(customization.rawValue, forKey: MenuPanelCustomization.preferenceKey)
        try await render(Dashboard(exclusionPreferences: preferences, initialPage: .menuPanel, preview: true,
                                   previewSnapshot: panelSample), "menuPanelCustomized", "状态面板 · 2 × 2 自定义布局")
        defaults.removeObject(forKey: MenuPanelCustomization.preferenceKey)
        let fakeDisk = try JSONDecoder().decode(DiskReport.self, from: Data(#"{"path":"/示例项目","scan_status":"complete","total_size":24576,"total_files":2,"entries":[{"name":"构建产物","path":"/示例项目/构建产物","scan_status":"complete","size":24576,"is_dir":true}],"large_files":[{"name":"示例资源.bin","path":"/示例项目/构建产物/示例资源.bin","size":16384}]}"#.utf8))
        for (id, title, large) in [("diskDirectory", "分析 · 目录结果", false), ("diskFiles", "分析 · 最大文件", true)] {
            try await render(Dashboard(exclusionPreferences: preferences, initialPage: .disk, preview: true,
                                       previewDisk: fakeDisk, previewLargeFiles: large), id, title)
        }
        let completeDistribution = try JSONDecoder().decode(DiskReport.self, from: Data(#"{"path":"/示例项目","scan_status":"complete","total_size":2155008,"entries":[{"name":"缓存","path":"/示例项目/缓存","scan_status":"complete","size":2097152,"is_dir":true,"modified_at":"2020-05-06T12:00:00Z"},{"name":"说明.MD","path":"/示例项目/说明.MD","scan_status":"complete","size":4096,"is_dir":false,"modified_at":"2021-06-07T12:00:00Z"},{"name":"样例.json","path":"/示例项目/样例.json","scan_status":"complete","size":53760,"is_dir":false},{"name":"占位","path":"/示例项目/占位","scan_status":"complete","size":0,"is_dir":false}]}"#.utf8))
        let partialDistribution = try JSONDecoder().decode(DiskReport.self, from: Data(#"{"path":"/示例项目","scan_status":"partial","total_size":126976,"entries":[{"name":"日志.log","path":"/示例项目/日志.log","scan_status":"complete","size":4096,"is_dir":false,"modified_at":"2021-06-07T12:00:00Z"},{"name":"缓存","path":"/示例项目/缓存","scan_status":"partial","size":122880,"is_dir":true,"modified_at":"INVALID"},{"name":"受限目录","path":"/示例项目/受限目录","scan_status":"unavailable","size":0,"is_dir":true},{"name":"未知.dat","path":"/示例项目/未知.dat","scan_status":"unknown","size":-1,"is_dir":false}]}"#.utf8))
        for (id, title, report) in [("diskDistribution", "分析 · 占用分布", completeDistribution), ("diskDistributionPartial", "分析 · 部分占用分布", partialDistribution)] {
            let view = Dashboard(exclusionPreferences: preferences, initialPage: .disk, preview: true,
                                 previewDisk: report, previewShowDistribution: true)
            try await render(view, id, title, size: CGSize(width: 1000, height: 900))
        }
        for (id, title, report) in [("diskTreemap", "分析 · 目录占用面积图", completeDistribution), ("diskTreemapPartial", "分析 · 部分结果面积图", partialDistribution)] {
            try await render(Dashboard(exclusionPreferences: preferences, initialPage: .disk, preview: true,
                                       previewDisk: report, previewShowTreemap: true), id, title)
        }
        func growthSample(folder: Int, file: Int) throws -> DiskReport {
            try JSONDecoder().decode(DiskReport.self, from: Data("""
                {"path":"/示例项目","overview":false,"scan_status":"complete","total_size":\(folder+file),
                 "entries":[{"name":"Build","path":"/示例项目/Build","size":\(folder),"is_dir":true,"scan_status":"complete"},
                            {"name":"trace.log","path":"/示例项目/trace.log","size":\(file),"is_dir":false,"scan_status":"complete"}]}
                """.utf8))
        }
        var growthSession = DirectoryComparisonSession()
        growthSession.accept(try growthSample(folder: 32768, file: 65536), forSelectedPath: "/示例项目")
        let growthReport = try growthSample(folder: 65536, file: 32768)
        growthSession.accept(growthReport, forSelectedPath: "/示例项目")
        guard let growthResult = growthSession.result else {
            Issue.record("The growth fixture must contain a comparison before rendering.")
            return
        }
        let diskGrowth = DashboardDiskPage(preview: true, busy: false, report: growthReport, directory: nil,
                            onChooseDirectory: {}, onRefresh: {}, onStop: {}, onPick: { _ in },
                            onReveal: { _, _ in }, showLargeFiles: .constant(false))
            .withGrowth(growthResult)
        try await render(diskGrowth, "diskGrowth", "分析 · 同目录扫描增长与减量")
        try await render(DiagnosticsPage(snapshot: nil, preview: true, navigate: { _ in }),
                         "diagnosticsEmpty", "诊断 · 尚无状态快照")
        let item = CandidateScan.Item(url: URL(fileURLWithPath: "/示例项目/.ruff_cache"), category: .testCache,
            reason: "项目包含 Ruff 配置。", matchedMarkers: ["ruff.toml"], measuredBytes: 16384, limitations: [],
            evidence: .init(openHandles: .notObserved, gitTracking: .notInWorktree))
        let blocked = CandidateScan.Item(url: URL(fileURLWithPath: "/示例项目/node_modules"), category: .dependencies,
            reason: "项目包含依赖锁文件。", matchedMarkers: ["package.json", "pnpm-lock.yaml"], measuredBytes: 8192, limitations: [],
            evidence: .init(openHandles: .found, gitTracking: .notTracked))
        let session = CandidateReviewSession(report: .init(items: [item, blocked], complete: true), exclusions: CandidateExclusions())
        session.review.apply(.all)
        func tagged<V: View>(_ view: V) -> some View {
            VStack(alignment: .leading, spacing: 14) {
                Text("预览样例 · 隔离项目，不是本机扫描结果").font(.caption).foregroundStyle(.secondary)
                view
            }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        try await render(tagged(CandidateReviewView(session: session, excludePath: { _ in }, excludeCategory: { _ in })), "candidateList", "清理 · 候选审查")
        try await render(tagged(CandidateDetailView(detail: blocked, review: session.review, close: {})), "candidateDetail", "清理 · 候选详情", size: CGSize(width: 650, height: 450))
        try await render(tagged(CandidateReviewSummaryView(session: session, selectionRevision: session.selectionRevision)), "candidateSelection", "清理 · 已选清单", size: CGSize(width: 650, height: 500))
        try preferences.update { try $0.addPath("/示例项目/node_modules/保留.txt"); $0.setCategory(.build, excluded: true) }
        try await render(tagged(CandidateExclusionsView(preferences: preferences)), "candidateRules", "清理 · 排除规则", size: CGSize(width: 720, height: 560))
        let firstBatchPreviews: Set<String> = ["apps-result", "apps-compact", "clean-compact", "optimize-compact",
                                               "disk-compact", "statusOverview", "status-compact"]
        let ids = Set(pages.map(\.id))
        try #require(firstBatchPreviews.isSubset(of: ids))
        try #require(pages.count == DesktopPage.allCases.count + 27 + statusCases.count + firstBatchPreviews.count)
        try #require(ids.count == pages.count)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(pages).write(to: dir.appendingPathComponent("manifest.json"), options: .withoutOverwriting)
    }
}
