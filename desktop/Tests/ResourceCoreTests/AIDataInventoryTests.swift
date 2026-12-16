import Foundation
import Testing
@testable import ResourceCore

@Test func aiDataInventoryReadsOnlyMetadataAndDoesNotFollowLinks() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("ai-inventory-\(UUID())")
    let workspace = root.appendingPathComponent(".codex/worktrees")
    let sessions = root.appendingPathComponent(".codex/sessions")
    let outside = root.appendingPathComponent("unrelated")
    for dir in [workspace, sessions, outside] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
    defer { try? fm.removeItem(at: root) }
    let payload = Data(repeating: 65, count: 17)
    let session = sessions.appendingPathComponent("session.jsonl")
    try payload.write(to: session)
    try Data(repeating: 66, count: 99).write(to: outside.appendingPathComponent("payload"))
    try fm.createSymbolicLink(at: workspace.appendingPathComponent("external"), withDestinationURL: outside)
    try fm.createSymbolicLink(at: root.appendingPathComponent(".codex/archived_sessions"), withDestinationURL: outside)
    let result = try AIDataInventory.scan(root, entryLimit: 500)
    let byID = Dictionary(uniqueKeysWithValues: result.map { ($0.id, $0) })
    #expect(byID[".codex/sessions"]?.logicalBytes == 17)
    #expect(byID[".codex/worktrees"]?.state == .partial)
    #expect(byID[".codex/worktrees"]?.logicalBytes == 0)
    #expect(byID[".codex/archived_sessions"]?.state == .unavailable)
    #expect(byID[".codex/archived_sessions"]?.logicalBytes == nil)
    #expect(try Data(contentsOf: session) == payload)
    #expect(try AIDataInventory.scan(sessions, entryLimit: 500).map(\.id) == [".codex/sessions"])
    #expect(try AIDataInventory.scan(root, entryLimit: 0).first { $0.id == ".codex/sessions" }?.state == .partial)
}

@Test func macAndAIPresetsStaySeparateAndHonorProtectedPaths() throws {
    let fm = FileManager.default
    let home = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("local-scan-\(UUID())")
    try fm.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: home) }
    let paths = ["Library/Caches/Google/Chrome", "Library/Logs/DiagnosticReports", "Library/Caches/Homebrew",
                 "Library/Caches/UnknownApp", "Library/Application Support/Google/Chrome", ".codex/sessions"]
    for path in paths {
        let leaf = home.appendingPathComponent(path)
        try fm.createDirectory(at: leaf, withIntermediateDirectories: true)
        try Data("test".utf8).write(to: leaf.appendingPathComponent("fixture"))
    }
    let mac = try AIDataInventory.scan(home, entryLimit: 64, scope: .mac)
    #expect(Set(mac.map(\.id)) == Set(paths.prefix(3)))
    #expect(Set(mac.map(\.category)) == [.browserCache, .appLogs, .developerCache])
    #expect(mac.allSatisfy { $0.logicalBytes == 4 && $0.state == .measured })
    #expect(try AIDataInventory.scan(home, entryLimit: 64, scope: .ai).map(\.id) == [".codex/sessions"])
    var rules = CandidateExclusions()
    try rules.addPath(home.appendingPathComponent(paths[0] + "/fixture").path)
    #expect(try !AIDataInventory.scan(home, entryLimit: 64, scope: .mac, exclusions: rules).contains { $0.category == .browserCache })
    #expect(try AIDataInventory.scan(home, entryLimit: 1, scope: .mac).contains { $0.state == .partial })
    #expect(try Data(contentsOf: home.appendingPathComponent(paths[0] + "/fixture")) == Data("test".utf8))
}
