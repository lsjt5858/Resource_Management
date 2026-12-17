import Foundation
import Testing
@testable import ResourceCore

@Test func appCommandAuditRejectsBrokenHelpersValidAppsAndUnrelatedLinks() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("command-audit-\(UUID())")
    let bin = root.appendingPathComponent("bin"), apps = root.appendingPathComponent("Applications")
    let live = apps.appendingPathComponent("Live.app/Contents/MacOS")
    try fm.createDirectory(at: live, withIntermediateDirectories: true)
    try fm.createDirectory(at: bin, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let dead = apps.appendingPathComponent("Moved.app/Contents/bin/tool").path
    let actual = live.appendingPathComponent("live"); try Data([0x11]).write(to: actual)
    let targets = ["abs":dead, "rel":"../Applications/Moved.app/Contents/MacOS/tool", "ok":actual.path, "missingHelper":live.appendingPathComponent("missing").path, "notApp":"../Applications/Foo/bin/cmd", "notContents":"../Applications/Foo.app/foo/cmd", "external":"/nonexistent-app-audit", "ambiguous":"../Applications/nonexistent/../Foo.app/Contents/helper"]
    for (name, target) in targets { try fm.createSymbolicLink(atPath: bin.appendingPathComponent(name).path, withDestinationPath: target) }
    let report = try AppCommandAudit.inspect(bins: [bin.path], apps: [apps.path]); #expect(report.incomplete.isEmpty)
    #expect(report.findings.map(\.id) == ["abs", "rel"].map { bin.appendingPathComponent($0).path }); #expect(report.findings.first?.target == dead)
    #expect(report.findings.allSatisfy { $0.bundle == apps.appendingPathComponent("Moved.app").path })
    for (name, target) in targets { #expect(try fm.destinationOfSymbolicLink(atPath: bin.appendingPathComponent(name).path) == target) }
    #expect(try AppCommandAudit.inspect(bins: [bin.path], apps: [apps.path], limit: 0).incomplete == [bin.path])
    #expect(try Data(contentsOf: actual) == Data([0x11]))
}

@Test func expandedOrbitCacheRulesMeasureOnlyTheNamedCacheLeaves() throws {
    let fm = FileManager.default, root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("orbit-leaves-\(UUID())")
    defer { try? fm.removeItem(at: root) }
    let mac = ["Library/Caches/com.microsoft.edgemac", "Library/Caches/BraveSoftware/Brave-Browser", "Library/Caches/Yarn", ".cache/uv", "Library/Application Support/Code/Cache"]
    let cursor = "Library/Application Support/Cursor/"
    let ai = ["Cache", "Code Cache", "GPUCache", "CachedData", "CachedExtensionVSIXs"].map { cursor + $0 }
    for name in mac + ai + [cursor + "User/workspaceStorage", "Library/Application Support/Code/User", "Library/Application Support/BraveSoftware/Brave-Browser/Default"] {
        let dir = root.appendingPathComponent(name); try fm.createDirectory(at: dir, withIntermediateDirectories: true); try Data([1,2,3]).write(to: dir.appendingPathComponent("fixture"))
    }
    for (scope, expected): (AIDataInventory.Scope, [String]) in [(.mac, mac + ai), (.ai, ai)] {
        let rows = try AIDataInventory.scan(root, entryLimit: 100, scope: scope)
        #expect(Set(rows.map(\.id)) == Set(expected)); #expect(rows.allSatisfy { $0.logicalBytes == 3 && $0.state == .measured })
    }
}
