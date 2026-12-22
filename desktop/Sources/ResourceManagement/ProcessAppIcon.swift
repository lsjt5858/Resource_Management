import AppKit
import SwiftUI

/// Caches read-only running-application icons for the process table. Only the
/// current process's own AppKit view queries `NSRunningApplication`; preview
/// and offscreen fixtures always use the neutral fallback without host reads.
@MainActor final class ProcessAppIconStore: ObservableObject {
    private var icons: [pid_t: NSImage] = [:]
    private var misses: Set<pid_t> = []

    func icon(for pid: Int) -> NSImage? {
        guard pid > 0, pid <= Int(Int32.max) else { return nil }
        let key = pid_t(pid)
        if let cached = icons[key] { return cached }
        if misses.contains(key) { return nil }
        guard let image = NSRunningApplication(processIdentifier: key)?.icon else {
            misses.insert(key)
            return nil
        }
        icons[key] = image
        return image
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
