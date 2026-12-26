import AppKit
import SwiftUI

/// Read-only AppKit lookup shared by the process list, stop section and icon
/// cache. `isApplication` keeps processes that AppKit identifies as a running
/// application bundle; system/helper processes without one are omitted.
@MainActor enum RunningApplicationLookup {
    static func application(for pid: Int) -> NSRunningApplication? {
        guard pid > 0, pid <= Int(Int32.max) else { return nil }
        return NSRunningApplication(processIdentifier: pid_t(pid))
    }

    static func isApplication(pid: Int) -> Bool {
        guard let app = application(for: pid) else { return false }
        let policy = app.activationPolicy
        return app.bundleURL != nil && (policy == .regular || policy == .accessory)
    }
}

/// Caches read-only running-application icons and app identity for the process
/// table. Only the current process's own AppKit view queries
/// `NSRunningApplication`; preview and offscreen fixtures always use the
/// neutral fallback without host reads.
@MainActor final class ProcessAppIconStore: ObservableObject {
    typealias IconLookup = @MainActor (Int) -> NSImage?
    typealias ApplicationLookup = @MainActor (Int) -> Bool

    private let iconLookup: IconLookup
    private let applicationLookup: ApplicationLookup
    private var icons: [pid_t: NSImage] = [:]
    private var misses: Set<pid_t> = []
    private var appStatus: [pid_t: Bool] = [:]

    init(
        iconLookup: IconLookup? = nil,
        applicationLookup: ApplicationLookup? = nil
    ) {
        self.iconLookup = iconLookup ?? { pid in
            RunningApplicationLookup.application(for: pid)?.icon
        }
        self.applicationLookup = applicationLookup ?? { pid in
            RunningApplicationLookup.isApplication(pid: pid)
        }
    }

    /// 只保留当前进程榜中的 PID，避免长时间停留状态页时缓存随 PID 变化无限增长。
    func retain(pids: [Int]) {
        let live = Set(pids.compactMap { pid -> pid_t? in
            guard pid > 0, pid <= Int(Int32.max) else { return nil }
            return pid_t(pid)
        })
        icons = icons.filter { live.contains($0.key) }
        misses = misses.intersection(live)
        appStatus = appStatus.filter { live.contains($0.key) }
    }

    func icon(for pid: Int) -> NSImage? {
        guard pid > 0, pid <= Int(Int32.max) else { return nil }
        let key = pid_t(pid)
        if let cached = icons[key] { return cached }
        if misses.contains(key) { return nil }
        guard let image = iconLookup(pid) else {
            misses.insert(key)
            return nil
        }
        icons[key] = image
        return image
    }

    func isApplication(pid: Int) -> Bool {
        guard pid > 0, pid <= Int(Int32.max) else { return false }
        let key = pid_t(pid)
        if let cached = appStatus[key] { return cached }
        let value = applicationLookup(pid)
        appStatus[key] = value
        return value
    }
}

struct ProcessAppIcon: View {
    let pid: Int
    var preview = false
    let store: ProcessAppIconStore
    var size: CGFloat = 16

    var body: some View {
        Group {
            if !preview, let image = store.icon(for: pid) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.white.opacity(0.12))
                    .overlay {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: size * 0.58))
                            .foregroundStyle(.white.opacity(0.5))
                    }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
