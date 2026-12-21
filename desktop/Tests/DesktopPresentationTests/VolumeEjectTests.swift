import Foundation
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor private final class MockVolumeEjectBackend: VolumeEjectBackend {
    var result = true
    var calls: [String] = []
    func eject(_ volume: MountedVolumesF061.Volume) async -> Bool {
        calls.append(volume.mountPath)
        return result
    }
}

@MainActor @Suite struct VolumeEjectTests {
    private func volume(_ path: String = "/Volumes/USB") -> MountedVolumesF061.Volume {
        MountedVolumesF061.Volume(name: "USB", mountPath: path, kind: .externalDevice)
    }

    @Test func volumeEjectRequiresConfirmationAndRejectsSystemVolumes() async {
        let backend = MockVolumeEjectBackend()
        let controller = VolumeEjectController(backend: backend)
        let unconfirmed = await controller.eject(volume(), confirmed: false)
        #expect(unconfirmed.title.contains("确认"))
        #expect(backend.calls.isEmpty)
        let system = await controller.eject(volume("/System/Volumes/Data"), confirmed: true)
        #expect(system.title.contains("系统卷"))
        #expect(backend.calls.isEmpty)
    }

    @Test func volumeEjectCallsUnmountAndReportsFailure() async {
        let backend = MockVolumeEjectBackend()
        let controller = VolumeEjectController(backend: backend)
        #expect(await controller.eject(volume(), confirmed: true) == .ejected("USB"))
        #expect(backend.calls == ["/Volumes/USB"])
        backend.result = false
        let failed = await controller.eject(volume(), confirmed: true)
        #expect(failed.title.contains("失败"))
        #expect(failed.title.contains("占用"))
    }
}
