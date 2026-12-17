import AppKit
import Foundation
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor @Test func ordinaryScanSharesOnlyCacheRulesAndValidatesPathActions() async throws {
    let fm = FileManager.default
    let home = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("cache-scope-\(UUID())")
    defer { try? fm.removeItem(at: home) }
    let cache = ["Library/Application Support/Claude/Cache", "Library/Application Support/Claude/Code Cache", "Library/Application Support/Claude/GPUCache", ".cache/opencode", "Library/Application Support/Cursor/Cache", "Library/Application Support/Cursor/Code Cache", "Library/Application Support/Cursor/GPUCache", "Library/Application Support/Cursor/CachedData", "Library/Application Support/Cursor/CachedExtensionVSIXs"]
    let manual = [".codex/sessions", ".codex/worktrees", ".local/share/claude/versions"]
    let other = ["Library/Application Support/Cursor/User/workspaceStorage", ".local/share/opencode/snapshot"]
    for (i,id) in (cache + manual + other).enumerated() {
        let url = home.appendingPathComponent(id); try fm.createDirectory(at: url, withIntermediateDirectories: true)
        try Data(repeating: 42, count: i+1).write(to: url.appendingPathComponent("private-payload"))
    }
    let state = LocalCleanInventoryState()
    var rules = CandidateExclusions()
    func scan() async throws {
        state.start(root: home, scope: .mac, rules: rules)
        let deadline = ContinuousClock.now + .seconds(8)
        while state.busy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(state.showingResult && !state.busy)
    }
    try await scan()
    let rows = try #require(state.items)
    #expect(rows.count == cache.count && Set(rows.map(\.id)) == Set(cache))
    #expect(rows.compactMap(\.logicalBytes).reduce(0,+) == UInt64((1...cache.count).reduce(0,+)))
    #expect(rows.allSatisfy { LocalScanGroup.group($0) == .ai && $0.state == .measured })
    let dedicated = try await AIDataInventory.scan(home, scope: .ai)
    #expect(Set(dedicated.map(\.id)) == Set(cache + manual))
    #expect(Set(dedicated.filter { !LocalScanGroup.eligible($0) }.map(\.id)) == Set(manual))
    let row = try #require(rows.first { $0.id == cache[4] })
    let board = NSPasteboard(name: .init("cache-path-test-\(UUID())")); defer { board.releaseGlobally() }
    var revealed: [URL] = []
    let handler = state.pathHandler(currentRules: { rules }, copy: { text in board.clearContents(); return board.setString(text, forType: .string) }, reveal: { revealed.append($0) })
    #expect(handler(row,.copy) == "已复制路径" && board.string(forType: .string) == row.path)
    #expect(handler(row,.reveal) == "已请求在访达中显示" && revealed.map(\.path) == [row.path])
    // Renaming or replacing the scanned directory must not redirect Finder.
    let url = URL(fileURLWithPath: row.path), saved = url.deletingLastPathComponent().appendingPathComponent("moved-cache")
    try fm.moveItem(at: url, to: saved); try fm.createDirectory(at: url, withIntermediateDirectories: false)
    #expect(handler(row,.reveal).contains("重新扫描")); try fm.removeItem(at: url)
    try fm.createSymbolicLink(at: url, withDestinationURL: saved)
    #expect(handler(row,.reveal).contains("重新扫描") && revealed.count == 1)
    let oldCount = board.changeCount
    try rules.addPath(saved.path); #expect(handler(row,.copy).contains("失效") && board.changeCount == oldCount)
    try rules.addPath(url.path); try await scan(); #expect(state.items?.contains { $0.id == row.id } == false)
    #expect(handler(row,.copy).contains("失效") && board.changeCount == oldCount)
    let privateFile = home.appendingPathComponent(manual[0] + "/private-payload")
    #expect(try Data(contentsOf: privateFile) == Data(repeating: 42, count: cache.count + 1))
}
