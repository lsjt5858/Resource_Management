import Foundation
import ResourceCore
import Testing
@testable import ResourceManagement

@MainActor @Test func twoCleanPlanetsFollowDistinctArcsIntoAndOutOfTheSameCenter() {
    let canvas = CGSize(width: 1000, height: 1000)
    func point(_ phase: CGFloat, moon: Bool) -> CGPoint {
        OrbitPosition.point(phase: phase, isMoon: moon, canvas: canvas)
    }
    let center = CGPoint(x: 500, y: 375)
    #expect(point(0, moon: false) == center)
    #expect(abs(point(1, moon: true).x - center.x) < 0.001)
    #expect(abs(point(1, moon: true).y - center.y) < 0.001)
    #expect(point(0, moon: true).x > center.x && point(0, moon: true).y < center.y)
    #expect(point(1, moon: false).x < center.x && point(1, moon: false).y > center.y)
    #expect(point(0.5, moon: true).y < (point(0, moon: true).y + point(1, moon: true).y) / 2)
    #expect(point(0.5, moon: false).y > (point(0, moon: false).y + point(1, moon: false).y) / 2)
    #expect(CleanPlanetMode.mac.other == .ai && CleanPlanetMode.ai.other == .mac)
}

@MainActor @Test func stoppedLocalScanCannotReplaceTheResultOfTheNextScan() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("clean-orbit-\(UUID())")
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root.appendingPathComponent("Library/Caches/Homebrew"), withIntermediateDirectories: true)
    let sessions = root.appendingPathComponent(".codex/sessions")
    try fm.createDirectory(at: sessions, withIntermediateDirectories: true)
    let fixture = Data("fixture".utf8)
    let session = sessions.appendingPathComponent("session.jsonl")
    try fixture.write(to: session)

    let state = LocalCleanInventoryState()
    state.start(root: root, scope: .mac, rules: CandidateExclusions())
    #expect(state.busy)
    state.stop()
    #expect(!state.busy && state.items == nil && !state.showingResult)
    state.start(root: root, scope: .ai, rules: CandidateExclusions())
    let deadline = ContinuousClock.now + .seconds(6)
    while state.busy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(!state.busy && state.showingResult)
    #expect(state.items?.map(\.id) == [".codex/sessions"])
    #expect(state.items?.first?.logicalBytes == UInt64(fixture.count))
    #expect(try Data(contentsOf: session) == fixture)
}
