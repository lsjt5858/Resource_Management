@testable import ResourceCore
import Testing

@Suite struct MountedVolumesF061Tests {
    private typealias Inventory = MountedVolumesF061
    private typealias Mount = Inventory.Mount
    private typealias Metadata = Inventory.Metadata

    @Test func unavailableMountTableDiffersFromSuccessfulEmptyInventory() {
        #expect(Inventory.snapshot(mounts: nil) { _ in nil } == .unavailable)
        #expect(Inventory.snapshot(mounts: []) { _ in nil } == .available([]))
    }

    @Test func protectedAndNetworkMountsNeverReachDiskMetadata() {
        let excluded = [
            mount("/", device: "/dev/disk3s3s1"),
            mount("/Volumes/Boot", isRoot: true),
            mount("/System/Volumes"),
            mount("/System/Volumes/Data"),
            mount("/Volumes/Share", local: false),
            mount("/Volumes/Snapshot", isSnapshot: true),
            mount("/dev", device: "devfs")
        ]
        var lookups = [String]()
        let result = Inventory.snapshot(mounts: excluded) { mount in
            lookups.append(mount.path)
            return nil
        }
        #expect(lookups.isEmpty)
        #expect(result == .available([]))
    }

    @Test func explicitInternalNetworkAndNonEjectableMediaAreExcluded() {
        let result = Inventory.snapshot(mounts: [
            mount("/Volumes/Internal"), mount("/Volumes/Network"), mount("/Volumes/Fixed")
        ]) { mount in
            switch mount.path {
            case "/Volumes/Internal":
                metadata(mount.path, internalDevice: true, deviceProtocol: "Virtual Interface", model: "Disk Image")
            case "/Volumes/Network":
                metadata(mount.path, network: true)
            default:
                metadata(mount.path, ejectable: false)
            }
        }
        #expect(result == .available([]))
    }

    @Test func classificationUsesDeviceMetadataAndNotVolumeNames() {
        let result = Inventory.snapshot(mounts: [
            mount("/Volumes/Image", device: "/dev/disk5s1"),
            mount("/Volumes/Virtual", device: "/dev/disk6s1"),
            mount("/Volumes/USB.dmg", device: "/dev/disk7s1")
        ]) { mount in
            switch mount.path {
            case "/Volumes/Image":
                metadata(mount.path, internalDevice: nil, deviceProtocol: "Virtual Interface", model: "Disk Image")
            case "/Volumes/Virtual":
                metadata(mount.path, name: "Disk Image", deviceProtocol: "Virtual Interface", model: "RAM Disk")
            default:
                metadata(mount.path, deviceProtocol: "USB")
            }
        }
        #expect(result == .available([
            .init(name: "Image", mountPath: "/Volumes/Image", kind: .diskImage),
            .init(name: "Disk Image", mountPath: "/Volumes/Virtual", kind: .unclassified),
            .init(name: "USB.dmg", mountPath: "/Volumes/USB.dmg", kind: .externalDevice)
        ]))
    }

    @Test func incompleteEvidenceDoesNotTurnIntoSuccessfulEmptyInventory() {
        let candidate = mount("/Volumes/Unknown")
        for unresolved in [
            nil,
            metadata(candidate.path, ejectable: nil),
            metadata(candidate.path, internalDevice: nil, deviceProtocol: "Virtual Interface"),
            metadata("/Volumes/Stale")
        ] {
            #expect(Inventory.snapshot(mounts: [candidate]) { _ in unresolved } == .unavailable)
        }

        let result = Inventory.snapshot(mounts: [candidate, mount("/Volumes/USB", device: "/dev/disk5s1")]) { mount in
            mount.path == candidate.path ? nil : metadata(mount.path, deviceProtocol: "USB")
        }
        #expect(result == .partial([.init(name: "USB", mountPath: "/Volumes/USB", kind: .externalDevice)]))
    }

    private func mount(
        _ path: String,
        device: String = "/dev/disk4s1",
        local: Bool = true,
        isRoot: Bool = false,
        isSnapshot: Bool = false
    ) -> Mount {
        .init(path: path, device: device, isLocal: local, isRoot: isRoot, isSnapshot: isSnapshot)
    }

    private func metadata(
        _ path: String,
        name: String? = nil,
        ejectable: Bool? = true,
        internalDevice: Bool? = false,
        network: Bool? = nil,
        deviceProtocol: String? = nil,
        model: String? = nil
    ) -> Metadata {
        .init(mountPath: path, name: name, isEjectable: ejectable, isInternal: internalDevice,
              isNetwork: network, deviceProtocol: deviceProtocol, deviceModel: model)
    }
}
