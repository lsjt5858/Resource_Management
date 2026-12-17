import AppKit
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor
@Suite struct AIWorktreeViewTests {
    /// 无边框离屏挂载；不激活前台，不显示窗口。
    private func mountOffscreen<V: View>(_ view: V) -> (host: NSWindow, root: NSHostingView<V>) {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let host = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 760),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        host.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: view)
        root.frame = CGRect(x: 0, y: 0, width: 900, height: 760)
        host.contentView = root
        root.layoutSubtreeIfNeeded()
        return (host, root)
    }

    @Test func worktreePreviewShowsDeterministicSamplesWithoutReadingHost() {
        let view = AIWorktreeView(preview: true)
        let report = view.shownReport
        #expect(report == AIWorktreeView.sampleReport)
        #expect(report?.checkedAt == AIWorktreeView.sampleNow)
        #expect(report?.idleDays == 30)
        #expect(report?.containersChecked == [
            ".claude/worktrees", ".codex/worktrees", ".t3/worktrees"
        ])
        #expect(report?.incomplete.isEmpty == false)
        #expect(report?.incomplete.allSatisfy { !$0.hasPrefix("/") } == true)

        let worktrees = report?.worktrees ?? []
        #expect(worktrees.allSatisfy { !$0.path.hasPrefix("/") && !$0.id.hasPrefix("/") })
        #expect(worktrees.contains { $0.hasTrackedChanges == true })
        #expect(worktrees.contains { $0.hasLocalOnlyFiles == true })
        #expect(worktrees.contains { ($0.uniqueCommitCount ?? 0) > 0 })
        #expect(worktrees.contains { $0.isLocked })
        #expect(worktrees.contains { $0.hasSubmoduleConfig })
        #expect(worktrees.contains {
            if case .unknown = $0.state { return true }
            return false
        })
        #expect(worktrees.contains { $0.isIdleCandidate })
        #expect(worktrees.contains { $0.isCompletedCandidate })
        #expect(worktrees.contains {
            $0.isIdleCandidate && !$0.retentionNotes.isEmpty
        })

        let (host, _) = mountOffscreen(view)
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
        #expect(view.shownReport == AIWorktreeView.sampleReport)
    }

    @Test func worktreeLiveViewStartsEmptyAndDoesNotAutoScan() {
        let view = AIWorktreeView(preview: false)
        #expect(view.shownReport == nil)

        let (host, _) = mountOffscreen(view)
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
        // 挂载本身不启动检查、不读取宿主目录。
        #expect(view.shownReport == nil)
    }
}
