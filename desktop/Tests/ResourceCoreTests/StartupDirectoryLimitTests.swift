import Foundation
@testable import ResourceCore

#if !MOLE_MEMORY_CHECK
import Testing
@Test func startupDirectoryLimitsAreIndependent() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("startup-limit-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    try await checkStartupDirectoryLimits(in: root)
}
#endif

func checkStartupDirectoryLimits(in root: URL) async throws {
    enum Failure: Error { case dirsNotIndependent, truncatedDirectoryNotReported, boundary }
    let fm = FileManager.default
    let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "example.limits"], format: .binary, options: 0)
    let item = try PropertyListSerialization.data(fromPropertyList: ["Label": "example.fixture.helper"], format: .binary, options: 0)
    func app(_ name: String, agents: Int, daemons: Int) throws -> URL {
        let url = root.appendingPathComponent("\(name).app", isDirectory: true)
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        for (directory, count) in [("LaunchAgents", agents), ("LaunchDaemons", daemons)] {
            let folder = contents.appendingPathComponent("Library/\(directory)", isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for n in 0..<count { try item.write(to: folder.appendingPathComponent("fixture-\(n).plist"), options: .withoutOverwriting) }
        }
        try info.write(to: contents.appendingPathComponent("Info.plist"), options: .withoutOverwriting)
        return url
    }
    let equal = try app("AtLimit", agents: 128, daemons: 4)
    let complete = try await StartupBundleInventory.scan(appURL: equal, budget: 15)
    guard complete.complete, complete.issues.isEmpty,
          complete.helpers.filter({ $0.kind == .launchAgent }).count == 128,
          complete.helpers.filter({ $0.kind == .launchDaemon }).count == 4 else { throw Failure.dirsNotIndependent }
    let over = try app("OverLimit", agents: 129, daemons: 3)
    let partial = try await StartupBundleInventory.scan(appURL: over, budget: 15)
    guard !partial.complete, partial.issues.count == 1 else { throw Failure.truncatedDirectoryNotReported }
    guard partial.helpers.filter({ $0.kind == .launchAgent }).count == 128,
          partial.helpers.filter({ $0.kind == .launchDaemon }).count == 3 else { throw Failure.boundary }
}
