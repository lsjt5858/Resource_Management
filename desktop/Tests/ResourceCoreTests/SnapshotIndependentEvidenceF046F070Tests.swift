import Foundation
import Testing
import ResourceCore

@Test func f046MalformedUsageDoesNotEraseIndependentKernelPressure() throws {
    let raw = #"{"memory":{"used":"bad","total":-1,"used_percent":110,"pressure":"normal","swap_available":true,"swap_used":0,"swap_total":0}}"#
    let s = try JSONDecoder().decode(Snapshot.self, from: Data(raw.utf8))
    #expect(s.memory?.used == nil && s.memory?.total == nil && s.memory?.used_percent == nil)
    #expect(s.memory?.pressure == "normal" && s.memory?.swap_available == true && s.memory?.swap_used == 0)
}

@Test func f070BrokenDiskDoesNotSwallowLowAccessoryOrProveLowDisk() throws {
    let raw = #"{"disks":[{"mount":"/","device":"a","total":100,"used":99},{"mount":"/","device":"b","total":"broken"}],"bluetooth":[{"name":"Fixture","connected":true,"battery":"Left 19%, Right 20%"}]}"#
    let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(raw.utf8))
    let result = SnapshotAlertsF070(snapshot:snapshot)
    #expect(result.rootRemainingBytes == nil)
    #expect(result.accessories.map(\.name) == ["Fixture"])
    #expect(result.accessories.first?.readings.map(\.percent) == [19])
}
