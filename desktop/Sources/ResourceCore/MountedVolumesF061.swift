import Darwin
import DiskArbitration
import Foundation
import IOKit

/// One read-only snapshot of mounted volumes whose media macOS reports as ejectable.
public enum MountedVolumesF061 {
    public struct Volume: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            case externalDevice
            case diskImage
            case unclassified
        }

        public let name: String
        public let mountPath: String
        public let kind: Kind
        // A mount path or BSD name may be reused after unplugging a device.
        public var mediaID: UInt64? = nil
    }

    public enum Snapshot: Equatable, Sendable {
        case available([Volume])
        case partial([Volume])
        case unavailable
    }

    struct Mount {
        let path: String
        let device: String
        let isLocal: Bool
        let isRoot: Bool
        let isSnapshot: Bool

        var isCandidate: Bool {
            isLocal && !isRoot && !isSnapshot && path.hasPrefix("/") && path != "/"
                && path != "/System/Volumes" && !path.hasPrefix("/System/Volumes/")
                && device.wholeMatch(of: #/\/dev\/disk[0-9]+(?:s[0-9]+)*/#) != nil
        }
    }

    struct Metadata {
        let mountPath: String?
        let name: String?
        let isEjectable: Bool?
        let isInternal: Bool?
        let isNetwork: Bool?
        let deviceProtocol: String?
        let deviceModel: String?
        var mediaID: UInt64? = nil
    }

    public static func read() -> Snapshot {
        guard let mounts = readMounts() else { return .unavailable }
        let session = mounts.contains(where: \.isCandidate) ? DASessionCreate(nil) : nil
        return snapshot(mounts: mounts) { mount in
            guard let session else { return nil }
            return readMetadata(device: mount.device, session: session)
        }
    }

    static func snapshot(mounts: [Mount]?, describe: (Mount) -> Metadata?) -> Snapshot {
        guard let mounts else { return .unavailable }
        var volumes = [Volume]()
        var incomplete = false
        for mount in mounts where mount.isCandidate {
            guard let metadata = describe(mount), let reportedPath = metadata.mountPath,
                  reportedPath.utf8.elementsEqual(mount.path.utf8) else {
                // The disk may have disappeared or changed mounts since getfsstat.
                incomplete = true
                continue
            }
            if metadata.isInternal == true || metadata.isNetwork == true || metadata.isEjectable == false {
                continue
            }

            // "Virtual Interface" alone also covers other virtual media such as RAM disks.
            let virtual = metadata.deviceProtocol == "Virtual Interface"
            let imageModel = metadata.deviceModel == "Disk Image"
            let isImage = virtual && imageModel
            guard metadata.isEjectable == true, metadata.isInternal == false || isImage else {
                incomplete = true
                continue
            }
            // Disk Arbitration sets DeviceInternal=false for an explicitly external bus.
            let kind: Volume.Kind = isImage ? .diskImage : (virtual || imageModel ? .unclassified : .externalDevice)
            let name = metadata.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            volumes.append(.init(
                name: name.isEmpty ? URL(fileURLWithPath: mount.path, isDirectory: true).lastPathComponent : name,
                mountPath: mount.path,
                kind: kind, mediaID: metadata.mediaID
            ))
        }
        if incomplete { return volumes.isEmpty ? .unavailable : .partial(volumes) }
        return .available(volumes)
    }

    private static func readMounts() -> [Mount]? {
        // MNT_NOWAIT reads the kernel mount table without asking filesystems to refresh.
        // Retry a full buffer rather than reporting a truncated table as complete.
        for _ in 0..<3 {
            let estimate = getfsstat(nil, 0, MNT_NOWAIT)
            guard estimate >= 0 else { return nil }
            let capacity = Int(estimate) + 8
            guard let byteCount = Int32(exactly: capacity * MemoryLayout<statfs>.stride) else { return nil }
            var buffer: [statfs] = .init(repeating: .init(), count: capacity)
            let count = buffer.withUnsafeMutableBufferPointer { entries in
                getfsstat(entries.baseAddress, byteCount, MNT_NOWAIT)
            }
            guard count >= 0 else { return nil }
            guard count < capacity else { continue }

            var mounts = [Mount]()
            for entry in buffer.prefix(Int(count)) where entry.f_flags & UInt32(MNT_LOCAL) != 0 {
                guard let path = fileSystemString(entry.f_mntonname),
                      let device = fileSystemString(entry.f_mntfromname) else { return nil }
                mounts.append(.init(
                    path: path,
                    device: device,
                    isLocal: true,
                    isRoot: entry.f_flags & UInt32(MNT_ROOTFS) != 0,
                    isSnapshot: entry.f_flags & UInt32(MNT_SNAPSHOT) != 0
                ))
            }
            return mounts
        }
        return nil
    }

    private static func fileSystemString<T>(_ field: T) -> String? {
        withUnsafeBytes(of: field) { bytes in
            guard let end = bytes.firstIndex(of: 0) else { return nil }
            return String(bytes: bytes[..<end], encoding: .utf8)
        }
    }

    private static func readMetadata(device: String, session: DASession) -> Metadata? {
        // Query by BSD device name so the read never has to walk a mount path.
        guard let disk = DADiskCreateFromBSDName(nil, session, device),
              let description = DADiskCopyDescription(disk) else { return nil }
        let fields = description as NSDictionary

        func flag(_ key: CFString) -> Bool? {
            guard let number = fields[key] as? NSNumber,
                  CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
            return number.boolValue
        }

        let media = DADiskCopyIOMedia(disk)
        var entryID: UInt64 = 0
        let identity: UInt64? = media != 0 && IORegistryEntryGetRegistryEntryID(media, &entryID) == KERN_SUCCESS ? entryID : nil
        if media != 0 { IOObjectRelease(media) }
        let volumeURL = fields[kDADiskDescriptionVolumePathKey] as? URL
        return .init(
            mountPath: volumeURL.flatMap { $0.isFileURL ? $0.path : nil },
            name: fields[kDADiskDescriptionVolumeNameKey] as? String,
            isEjectable: flag(kDADiskDescriptionMediaEjectableKey),
            isInternal: flag(kDADiskDescriptionDeviceInternalKey),
            isNetwork: flag(kDADiskDescriptionVolumeNetworkKey),
            deviceProtocol: fields[kDADiskDescriptionDeviceProtocolKey] as? String,
            deviceModel: fields[kDADiskDescriptionDeviceModelKey] as? String,
            mediaID: identity
        )
    }
}
