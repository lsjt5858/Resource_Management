import Foundation
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor private final class RecordingStatusSink: StatusNotificationSinkF070 {
    var allowed = false
    var accept = true
    var requests = 0
    var posts: [StatusNotificationF070.Kind] = []
    func requestPermission() async -> Bool { requests += 1; return allowed }
    func post(_ notice: StatusNotificationF070) async -> Bool { posts.append(notice.kind); return accept }
}

private func noticeSnapshot(total: Int64 = 100_000_000_000, used: Int64 = 99_000_000_000,
                            battery: String = "Left 19%, Right 20%", connected: Bool = true) throws -> Snapshot {
    let json = """
    {"disks":[{"mount":"/","device":"fixture","total":\(total),"used":\(used)}],
     "bluetooth":[{"name":"Fixture","connected":\(connected),"battery":"\(battery)"}]}
    """
    return try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
}

@MainActor @Test func notificationConsentThresholdsAndPreferencesUseAnIsolatedReceiver() async throws {
    let defaults = try #require(UserDefaults(suiteName: "f070.acceptance.\(UUID())"))
    let sink = RecordingStatusSink()
    let service = StatusNotificationCoordinatorF070(defaults: defaults, sink: sink)
    let low = try noticeSnapshot()
    await service.consume(low)
    #expect(sink.requests == 0 && sink.posts.isEmpty)
    #expect(await service.setEnabled(.disk, true) == false)
    #expect(!service.enabled(.disk))
    sink.allowed = true
    #expect(await service.setEnabled(.disk, true))
    #expect(!service.enabled(.accessories))
    await service.consume(low)
    await service.consume(low)
    #expect(sink.posts == [.disk])
    let unknown = try JSONDecoder().decode(Snapshot.self, from: Data("{}".utf8))
    await service.consume(unknown)
    await service.consume(low)
    #expect(sink.posts == [.disk])
    #expect(await service.setEnabled(.accessories, true))
    #expect(await service.setEnabled(.disk, false))
    await service.consume(try noticeSnapshot(used: 90_000_000_000, battery: "20%"))
    await service.consume(try noticeSnapshot(battery: "1%", connected: false))
    #expect(sink.posts == [.disk])
    await service.consume(low)
    #expect(sink.posts == [.disk, .accessories])
    let restarted = StatusNotificationCoordinatorF070(defaults: defaults, sink: sink)
    #expect(!restarted.enabled(.disk) && restarted.enabled(.accessories))
    #expect(sink.requests == 3)
}

@MainActor @Test func notificationDeliveryDoesNotLatchFailureOrTreatThresholdAsLow() async throws {
    let defaults = try #require(UserDefaults(suiteName: "f070.acceptance.\(UUID())"))
    let sink = RecordingStatusSink()
    sink.allowed = true
    let service = StatusNotificationCoordinatorF070(defaults: defaults, sink: sink)
    #expect(await service.setEnabled(.disk, true))
    await service.consume(try noticeSnapshot(used: 90_000_000_000)) // exactly 10%
    await service.consume(try noticeSnapshot(total: 400_000_000_000, used: 370_000_000_000)) // exactly 30 GB
    await service.consume(try noticeSnapshot(total: 20, used: 21))
    #expect(sink.posts.isEmpty)
    sink.accept = false
    await service.consume(try noticeSnapshot())
    sink.accept = true
    await service.consume(try noticeSnapshot())
    await service.consume(try noticeSnapshot())
    #expect(sink.posts == [.disk, .disk])
    await service.consume(try noticeSnapshot(used: 90_000_000_000))
    await service.consume(try noticeSnapshot())
    #expect(sink.posts == [.disk, .disk, .disk])
    #expect(sink.requests == 1)
}
