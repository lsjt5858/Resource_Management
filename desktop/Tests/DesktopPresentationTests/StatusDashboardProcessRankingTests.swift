import AppKit
import SwiftUI
import Testing
import Vision
@testable import ResourceCore
@testable import ResourceManagement

@MainActor @Suite struct StatusDashboardProcessRankingTests {
    @Test func statusRouteShowsTheRankingAndPreservesMissingMetrics() async throws {
        let fixture = try snapshot(#"""
            {"collected_at":"outer-snapshot-marker","process_collected_at":"2020-01-02T03:04:56Z",
             "process_stale":true,"top_processes":[
                {"pid":51,"ppid":1,"name":"Fixture Worker","cpu":101.5,"memory_bytes":4096},
                {"pid":510,"name":"argv-only-fixture","command":"secret-fixture","cpu":0,"memory_bytes":0},
                {"pid":42,"ppid":1,"name":"Fixture Helper"},
                {"pid":11,"ppid":1,"name":"Fixture Indexer","cpu":0},
                {"pid":22,"ppid":1,"name":"Fixture Writer","cpu":0},
                {"pid":33,"ppid":1,"name":"Fixture Outside Limit","cpu":0}]}
            """#)
        let defaults = try #require(UserDefaults(suiteName: "ResourceManagement.F051.\(UUID())"))
        let dashboard = Dashboard(exclusionPreferences: CandidateExclusionPreferences(defaults: defaults),
                                  initialPage: .status, preview: true, previewSnapshot: fixture)
        let host = try await Offscreen(dashboard, width: 820)
        let text = try host.renderedText()
        try #require(text.contains("状态仪表盘"))
        try #require(text.contains("进程"), "The status route must render the process card.")
        #expect(text.contains("缓存已陈旧"))
        #expect(text.split(separator: "\n").contains {
            $0.contains("进程采样时间") && $0.contains("2020") && $0.contains(":56")
        })
        #expect(text.contains("FixtureWorker") && text.contains("101.5%"))
        #expect(text.contains("名称未采集") && text.contains("PID510"))
        #expect(text.contains("CPU0.0%"))
        // Vision can read the narrow zero glyph in "0 B" as a capital O.
        #expect(text.contains("驻留内存0B") || text.contains("驻留内存OB"), "\(text)")
        #expect(text.contains("CPU未采集") && text.contains("驻留内存未采集"))
        let worker = try #require(text.range(of: "FixtureWorker"))
        let helper = try #require(text.range(of: "FixtureHelper"))
        #expect(worker.lowerBound < helper.lowerBound)
        // Every returned process is echoed; command-line arguments are still never displayed.
        #expect(text.contains("FixtureOutsideLimit"))
        #expect(!text.contains("argv-only-fixture") && !text.contains("secret-fixture"))
    }

    @Test func compactProcessTableSortsAllRowsAndKeepsUnknownLast() async throws {
        let fixture = try snapshot(#"""
            {"process_collected_at":"2026-12-11T02:21:00Z","process_stale":false,
             "processes":[
                {"pid":51,"ppid":1,"name":"Fixture Worker","cpu":101.5,"memory_bytes":4096},
                {"pid":32,"ppid":1,"name":"Fixture Helper"},
                {"pid":62,"ppid":1,"name":"Fixture Writer","cpu":0,"memory_bytes":8192},
                {"pid":71,"ppid":1,"name":"Fixture Editor","cpu":20,"memory_bytes":4096},
                {"pid":81,"ppid":1,"name":"Fixture Reader","cpu":10},
                {"pid":41,"ppid":1,"name":"Fixture Outside Limit","memory_bytes":9000}]}
            """#)
        let ranking = fixture.processRanking
        let rows = try #require(ranking.rows)
        #expect(rows.count == 6)
        let indices = ranking.displayedIndices(matching: "Fixture")
        #expect(indices == [0, 1, 2, 3, 4, 5])
        #expect(ProcessRankingContent.sorted(indices, in: rows, by: .memory, ascending: false) == [5, 2, 0, 3, 1, 4])
        #expect(ProcessRankingContent.sorted(indices, in: rows, by: .memory, ascending: true) == [0, 3, 2, 5, 1, 4])
        #expect(ProcessRankingContent.sorted(indices, in: rows, by: .cpu, ascending: false) == [0, 3, 4, 2, 1, 5])
        let host = try await Offscreen(ProcessRankingContent(ranking: ranking, preview: true, compactTable: true), width: 1176, height: 420)
        let text = try host.renderedText()
        #expect(text.contains("FixtureWorker") && text.contains("101.5") && text.contains("FixtureReader"))
        #expect(text.contains("8KB") || text.contains("8kB"))
        #expect(text.contains("进程采样时间") && text.contains("2026"))
        #expect(text.contains("FixtureOutsideLimit"))
        if let output = ProcessInfo.processInfo.environment["RESOURCE_PARITY_RENDER_DIR"] {
            let image = try #require(host.view.bitmapImageRepForCachingDisplay(in: host.view.bounds))
            host.view.cacheDisplay(in: host.view.bounds, to: image)
            try #require(image.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: output).appendingPathComponent("process-table.png"))
        }
    }

    @Test func processListKeepsOnlyApplicationRowsWhenAppFilterHidesSystemProcesses() async throws {
        let fixture = try snapshot(#"""
            {"process_collected_at":"2026-12-11T02:21:00Z","process_stale":false,"processes":[
                {"pid":51,"ppid":1,"name":"Fixture Worker","cpu":101.5,"memory_bytes":4096},
                {"pid":32,"ppid":1,"name":"Fixture Helper"},
                {"pid":62,"ppid":1,"name":"Fixture Writer","cpu":0,"memory_bytes":8192},
                {"pid":41,"ppid":1,"name":"System Daemon","memory_bytes":9000}]}
            """#)
        let view = ProcessRankingContent(ranking: fixture.processRanking, preview: true, compactTable: true,
                                         appProcessFilter: { pid in pid == 51 || pid == 62 })
        let host = try await Offscreen(view, width: 1176, height: 420)
        let text = try host.renderedText()
        #expect(text.contains("FixtureWorker") && text.contains("FixtureWriter"))
        #expect(!text.contains("FixtureHelper") && !text.contains("SystemDaemon"))
        // Fixture rows keep deterministic names without querying host AppKit identity.
        #expect(text.contains("名称（2）") || text.contains("名称(2)"), "\(text)")
    }

    @Test func processListDistinguishesNoApplicationRowsFromUnavailableRanking() async throws {
        let fixture = try snapshot(#"""
            {"processes":[{"pid":32,"ppid":1,"name":"System Daemon"}]}
            """#)
        let view = ProcessRankingContent(ranking: fixture.processRanking, preview: true, compactTable: true,
                                         appProcessFilter: { _ in false })
        let host = try await Offscreen(view, width: 1176, height: 220)
        let text = try host.renderedText()
        #expect(text.contains("未发现带应用图标的进程"))
    }

    @Test func processAppIconStoreEvictsDepartedPIDs() {
        var iconLookups = 0
        var appLookups = 0
        let image = NSImage(size: NSSize(width: 4, height: 4))
        let store = ProcessAppIconStore(
            iconLookup: { _ in iconLookups += 1; return image },
            applicationLookup: { _ in appLookups += 1; return true }
        )
        #expect(store.icon(for: 100) === image)
        #expect(store.icon(for: 100) === image)
        #expect(store.isApplication(pid: 100))
        #expect(store.isApplication(pid: 100))
        #expect(iconLookups == 1 && appLookups == 1)

        store.retain(pids: [200])
        #expect(store.icon(for: 100) === image)
        #expect(store.isApplication(pid: 100))
        #expect(iconLookups == 2 && appLookups == 2)

        var missLookups = 0
        let missStore = ProcessAppIconStore(
            iconLookup: { _ in missLookups += 1; return nil },
            applicationLookup: { _ in false }
        )
        #expect(missStore.icon(for: 100) == nil)
        #expect(missStore.icon(for: 100) == nil)
        #expect(missLookups == 1)
        missStore.retain(pids: [200])
        #expect(missStore.icon(for: 100) == nil)
        #expect(missLookups == 2)
    }

    @Test(arguments: [
        (#"{"collected_at":"2020-01-02T03:04:56Z"}"#, "未取得进程榜", false),
        (#"{"top_processes":null,"process_stale":true}"#, "未取得进程榜", true),
        (#"{"top_processes":[],"process_stale":false}"#, "进程榜为空", false),
        (#"{"top_processes":[],"process_stale":true}"#, "进程榜为空", true)
    ])
    func statusPageDistinguishesUnavailableAndEmptySamples(json: String, message: String, stale: Bool) async throws {
        let host = try await Offscreen(page(try snapshot(json)), width: 360)
        let text = try host.renderedText()
        #expect(text.contains(message))
        #expect(text.contains("缓存已陈旧") == stale)
        #expect(text.split(separator: "\n").contains { $0.contains("进程采样时间") && $0.contains("未采集") })
        #expect(!text.contains("没有匹配的进程"))
    }

    @Test func nativeSearchEditsTheNarrowStatusPageWithoutRefreshing() async throws {
        let fixture = try snapshot(#"""
            {"top_processes":[
                {"pid":51,"ppid":1,"name":"Fixture Worker with a very long name for narrow layout","cpu":102.5},
                {"pid":510,"ppid":1,"name":"Fixture Helper","cpu":5},
                {"pid":52,"ppid":1,"name":"Fixture WORKER Two","cpu":2},
                {"pid":11,"ppid":1,"name":"Fixture Indexer","cpu":1},
                {"pid":22,"ppid":1,"name":"Fixture Writer","cpu":0},
                {"pid":33,"ppid":1,"name":"Fixture Outside Limit","cpu":0}]}
            """#)
        let host = try await Offscreen(page(fixture), width: 360)
        let search = try #require(host.textField, "The ranking needs a native keyboard-editable search field.")
        #expect(search.acceptsFirstResponder)
        let fieldFrame = search.convert(search.bounds, to: host.view)
        #expect(fieldFrame.minX >= 0 && fieldFrame.maxX <= host.view.bounds.maxX)
        try #require(host.window.makeFirstResponder(search))
        let editor = try #require(search.currentEditor() as? NSTextView)

        func type(_ value: String) async throws {
            editor.selectAll(nil)
            if value.isEmpty { editor.deleteBackward(nil) }
            else { editor.insertText(value, replacementRange: editor.selectedRange()) }
            try await host.update()
        }

        try await type(" 51 ")
        var text = try host.renderedText()
        #expect(text.contains("PID51") && text.contains("CPU102.5%") && text.contains("驻留内存未采集"))
        #expect(!text.contains("PID510") && !text.contains("PID52"))
        try await type("wOrKeR")
        text = try host.renderedText()
        #expect(text.contains("PID51") && text.contains("PID52"))
        #expect(!text.contains("PID510"))
        try await type("Outside Limit")
        text = try host.renderedText()
        #expect(text.contains("PID33"))
        #expect(!text.contains("PID51") && !text.contains("PID510"))
        #expect(!text.contains("进程榜为空") && !text.contains("未取得进程榜"))
        try await type("NoSuchProcess")
        text = try host.renderedText()
        #expect(text.contains("没有匹配的进程"))
        try await type("")
        text = try host.renderedText()
        #expect(text.contains("PID510"))
        #expect(!text.contains("没有匹配的进程"))
        #expect(!NSApp.isActive && !host.window.isVisible)
    }

    private func snapshot(_ json: String) throws -> Snapshot {
        try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
    }

    private func page(_ snapshot: Snapshot) -> StatusDashboardPage {
        StatusDashboardPage(preview: true, busy: false, snapshot: snapshot,
                            onRefresh: { Issue.record("Filtering must not refresh the status snapshot.") },
                            onStop: { Issue.record("Filtering must not stop a status read.") })
    }

    @MainActor private final class Offscreen {
        let view: NSView
        let window: NSWindow

        init<Content: View>(_ content: Content, width: CGFloat, height: CGFloat = 1100) async throws {
            let app = NSApplication.shared
            if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
            try #require(app.activationPolicy() == .prohibited && !app.isActive)
            let size = CGSize(width: width, height: height)
            let view = NSHostingView(rootView: content
                .environment(\.locale, Locale(identifier: "en_US"))
                .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
                .environment(\.colorScheme, .dark)
                .frame(width: size.width, height: size.height)
                .background(Color(nsColor: .windowBackgroundColor)))
            let frame = CGRect(origin: .zero, size: size)
            window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = view
            view.frame = frame
            self.view = view
            try await update()
        }

        func update() async throws {
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(75))
            window.displayIfNeeded()
            view.layoutSubtreeIfNeeded()
            try #require(!window.isVisible && !NSApp.isActive)
        }

        var textField: NSTextField? {
            func find(in view: NSView) -> NSTextField? {
                if let field = view as? NSTextField, field.isEditable { return field }
                return view.subviews.lazy.compactMap { find(in: $0) }.first
            }
            return find(in: view)
        }

        // An unordered window has no SwiftUI accessibility tree. Inspect the
        // native pixels in memory without enabling system accessibility or activation.
        func renderedText() throws -> String {
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let image = try #require(rep.cgImage)
            let request = VNRecognizeTextRequest()
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            try VNImageRequestHandler(cgImage: image).perform([request])
            return (request.results ?? [])
                .sorted { $0.boundingBox.midY > $1.boundingBox.midY }
                .compactMap { $0.topCandidates(1).first?.string.filter { !$0.isWhitespace } }
                .joined(separator: "\n")
        }
    }
}
