import Combine
import DiskArbitration
import IOKit
import Foundation
import ResourceCore

enum VolumeEjectOutcome: Equatable, Sendable {
    case ejected(String)
    case blocked(String)
    case failed(String)

    var title: String {
        switch self {
        case .ejected(let name): return "已弹出 \(name)。"
        case .blocked(let reason): return "已阻止：\(reason)"
        case .failed(let reason): return "失败：\(reason)"
        }
    }
}

@MainActor
protocol VolumeEjectBackend: AnyObject {
    func eject(_ volume: MountedVolumesF061.Volume) async -> Bool
}

@MainActor
final class ProcessVolumeEjectBackend: VolumeEjectBackend {
    private final class Completion {
        let continuation: CheckedContinuation<Bool, Never>
        init(_ c: CheckedContinuation<Bool, Never>) { continuation = c }
    }

    func eject(_ volume: MountedVolumesF061.Volume) async -> Bool {
        guard let identity = volume.mediaID, volume.kind != .unclassified else { return false }
        let rows: [MountedVolumesF061.Volume]
        switch MountedVolumesF061.read() {
        case .available(let v), .partial(let v): rows = v
        case .unavailable: return false
        }
        guard rows.contains(volume), let session = DASessionCreate(nil),
              let disk = DADiskCreateFromVolumePath(nil, session, URL(fileURLWithPath: volume.mountPath) as CFURL),
              let whole = DADiskCopyWholeDisk(disk) else { return false }
        let media = DADiskCopyIOMedia(disk)
        guard media != 0 else { return false }
        defer { IOObjectRelease(media) }
        var liveID: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(media, &liveID) == KERN_SUCCESS, liveID == identity else { return false }
        DASessionSetDispatchQueue(session, .main)
        defer { DASessionSetDispatchQueue(session, nil) }
        // Both operations use the retained disk objects rather than resolving a path again.
        let unmounted: Bool = await withCheckedContinuation { c in
            DADiskUnmount(whole, DADiskUnmountOptions(kDADiskUnmountOptionWhole), { _, reason, ptr in
                Unmanaged<Completion>.fromOpaque(ptr!).takeRetainedValue().continuation.resume(returning: reason == nil)
            }, Unmanaged.passRetained(Completion(c)).toOpaque())
        }
        guard unmounted else { return false }
        return await withCheckedContinuation { c in
            DADiskEject(whole, DADiskEjectOptions(kDADiskEjectOptionDefault), { _, reason, ptr in
                Unmanaged<Completion>.fromOpaque(ptr!).takeRetainedValue().continuation.resume(returning: reason == nil)
            }, Unmanaged.passRetained(Completion(c)).toOpaque())
        }
    }
}

/// F187 · 外盘及磁盘镜像真实弹出控制器。
///
/// 只处理系统已识别为可弹出的卷；确认后调用 Disk Arbitration 整盘卸载与设备弹出 弹出，
/// 系统卷、根卷与卷路径变化一律阻止；占用或失败时给出明确提示，不强制卸载。
@MainActor
final class VolumeEjectController: ObservableObject {
    static let shared = VolumeEjectController()

    @Published private(set) var lastMessage: String?

    private let backend: VolumeEjectBackend

    init(backend: VolumeEjectBackend = ProcessVolumeEjectBackend()) {
        self.backend = backend
    }

    @discardableResult
    func eject(_ volume: MountedVolumesF061.Volume, confirmed: Bool) async -> VolumeEjectOutcome {
        guard confirmed else {
            let outcome = VolumeEjectOutcome.blocked("尚未确认弹出 \(volume.name)。")
            lastMessage = outcome.title
            return outcome
        }
        guard volume.mountPath.hasPrefix("/"), volume.mountPath != "/",
              volume.mountPath != "/System/Volumes", !volume.mountPath.hasPrefix("/System/Volumes/") else {
            let outcome = VolumeEjectOutcome.blocked("系统卷不允许弹出。")
            lastMessage = outcome.title
            return outcome
        }
        guard await backend.eject(volume) else {
            let outcome = VolumeEjectOutcome.failed("无法弹出 \(volume.name)，设备身份已变化、仍被应用占用，或系统未确认整盘弹出。")
            lastMessage = outcome.title
            return outcome
        }
        let outcome = VolumeEjectOutcome.ejected(volume.name)
        lastMessage = outcome.title
        return outcome
    }
}
