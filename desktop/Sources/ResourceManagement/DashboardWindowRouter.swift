import AppKit
import SwiftUI

/// Keep only weak window references. A request made with no window survives until the new scene attaches.
@MainActor final class DashboardWindowRouter {
    static let shared = DashboardWindowRouter()
    private let windows = NSHashTable<DashboardWindowBinding.Anchor>.weakObjects()
    var openNew: (() -> Void)?
    private var pendingPanel = false
    func attach(_ anchor: DashboardWindowBinding.Anchor) {
        guard anchor.window != nil else { return }; windows.add(anchor)
        if pendingPanel { pendingPanel = false; Task { @MainActor [weak anchor] in anchor?.showPanel?() } }
    }
    func show(panel: Bool) {
        NSApp.activate(ignoringOtherApps: true)
        let candidates = windows.allObjects.filter { $0.window?.isVisible == true || $0.window?.isMiniaturized == true }
        if let anchor = candidates.first(where: { $0.window?.isKeyWindow == true }) ?? candidates.first,
           let window = anchor.window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            if panel { anchor.showPanel?() }
        } else {
            pendingPanel = panel; openNew?()
        }
    }
}
struct DashboardWindowBinding: NSViewRepresentable {
    let openNew: () -> Void
    let showPanel: () -> Void
    final class Anchor: NSView {
        var showPanel: (() -> Void)?
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); DashboardWindowRouter.shared.attach(self) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Anchor { let view = Anchor(); updateNSView(view, context: context); return view }
    func updateNSView(_ view: Anchor, context: Context) { view.showPanel = showPanel; DashboardWindowRouter.shared.openNew = openNew }
}
