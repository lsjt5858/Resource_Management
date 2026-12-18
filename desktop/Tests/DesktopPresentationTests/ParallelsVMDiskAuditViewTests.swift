import AppKit
import ResourceCore
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor
@Suite struct ParallelsVMDiskViewTests {
    private func mountOffscreen<V: View>(_ view: V) -> (host: NSWindow, root: NSHostingView<V>) {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let host = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 1200),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        host.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: view)
        root.frame = CGRect(x: 0, y: 0, width: 900, height: 1200)
        host.contentView = root
        root.layoutSubtreeIfNeeded()
        return (host, root)
    }

    @Test func parallelsVMViewPreviewShowsDeterministicSampleWithoutReadingHost() {
        let view = ParallelsVMDiskAuditView(preview: true)
        #expect(view.shownReport == ParallelsVMDiskAuditView.sampleReport)
        let sample = ParallelsVMDiskAuditView.sampleReport
        #expect(sample.vms.count == 2)
        #expect(sample.vms.allSatisfy { !$0.path.hasPrefix("/") })
        #expect(sample.vms.allSatisfy { vm in vm.disks.allSatisfy { !$0.path.hasPrefix("/") } })
        #expect(sample.vms.flatMap(\.disks).allSatisfy { $0.logicalBytes != nil && !$0.isPartial })
        #expect(ParallelsVMDiskAudit.note.contains("只读"))

        let (host, _) = mountOffscreen(view)
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
        #expect(view.shownReport == ParallelsVMDiskAuditView.sampleReport)
    }

    @Test func parallelsVMViewLiveStartsEmptyAndDoesNotAutoScan() {
        let view = ParallelsVMDiskAuditView(preview: false)
        #expect(view.shownReport == nil)
        let (host, _) = mountOffscreen(view)
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
        #expect(view.shownReport == nil)
    }
}
