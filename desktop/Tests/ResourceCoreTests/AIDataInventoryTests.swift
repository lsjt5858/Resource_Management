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
