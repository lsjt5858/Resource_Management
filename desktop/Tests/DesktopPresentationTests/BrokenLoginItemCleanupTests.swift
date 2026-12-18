import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor
@Suite struct BrokenLoginItemCleanupTests {
    @Test func brokenLoginScanFiltersDomainsVolumesAndDuplicates() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("broken-login-\(UUID())", isDirectory: true)
        let userRoot = root.appendingPathComponent("LaunchAgents", isDirectory: true)
        let volumesRoot = root.appendingPathComponent("Volumes", isDirectory: true)
        try FileManager.default.createDirectory(at: userRoot, withIntermediateDirectories: true)
        let mountedVolume = volumesRoot.appendingPathComponent("Mounted", isDirectory: true)
        try FileManager.default.createDirectory(at: mountedVolume, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let userPlist = userRoot.appendingPathComponent("dev.example.broken.plist").path
        let localPlist = "/Library/LaunchAgents/dev.example.local.plist"
        let volumePlist = userRoot.appendingPathComponent("dev.example.volume.plist").path
        let mountedPlist = userRoot.appendingPathComponent("dev.example.mounted.plist").path
        let outsidePlist = "/tmp/dev.example.outside.plist"

        func finding(id: String, domain: StartupDomain, fileName: String, programPath: String) -> LaunchdProgramAudit.Finding {
            LaunchdProgramAudit.Finding(
                id: id, domain: domain, label: id, fileName: fileName, programPath: programPath
            )
        }
        let audit = LaunchdProgramAudit.Report(
            findings: [
                finding(id: userPlist, domain: .userAgent, fileName: "dev.example.broken.plist", programPath: "/opt/missing/broken"),
                finding(id: userPlist, domain: .userAgent, fileName: "dev.example.broken.plist", programPath: "/opt/missing/broken"),
                finding(id: localPlist, domain: .localAgent, fileName: "dev.example.local.plist", programPath: "/opt/missing/local"),
                finding(id: volumePlist, domain: .userAgent, fileName: "dev.example.volume.plist", programPath: "/Volumes/Unmounted/bin/helper"),
                finding(id: mountedPlist, domain: .userAgent, fileName: "dev.example.mounted.plist", programPath: "/Volumes/Mounted/bin/helper"),
                finding(id: outsidePlist, domain: .userAgent, fileName: "dev.example.outside.plist", programPath: "/opt/missing/out")
            ],
            checked: 6, skippedUnverifiable: 1, malformed: 1, unreadable: 0, incomplete: [], checkedSources: []
        )
        let controller = BrokenLoginItemCleanupController(
            auditProvider: { audit },
            userRoot: userRoot,
            volumesRoot: volumesRoot,
            moveToTrash: { _ in },
            stopService: { _ in }
        )
        #expect(controller.report == nil)
        controller.scan()
        let report = try #require(controller.report)
        #expect(report.candidates.map(\.id) == [mountedPlist, userPlist].sorted())
        #expect(report.checked == 6)
        #expect(report.malformed == 1)
        #expect(report.skipped.contains { $0.fileName == "dev.example.local.plist" })
        #expect(report.skipped.contains { $0.fileName == "dev.example.volume.plist" && $0.reason.contains("外接卷") })
        #expect(report.skipped.contains { $0.fileName == "dev.example.outside.plist" })
    }

    @Test func brokenLoginRemoveStopsServiceTrashesPlistAndHandlesFailures() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("broken-login-remove-\(UUID())", isDirectory: true)
        let userRoot = root.appendingPathComponent("LaunchAgents", isDirectory: true)
        let trashRoot = root.appendingPathComponent("Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: userRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: trashRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let plist = userRoot.appendingPathComponent("dev.example.broken.plist")
        try Data("plist".utf8).write(to: plist)

        let finding = LaunchdProgramAudit.Finding(
            id: plist.path, domain: .userAgent, label: "dev.example.broken",
            fileName: "dev.example.broken.plist", programPath: "/opt/missing/broken"
        )
        let audit = LaunchdProgramAudit.Report(
            findings: [finding], checked: 1, skippedUnverifiable: 0, malformed: 0, unreadable: 0,
            incomplete: [], checkedSources: []
        )
        var stoppedLabels: [String] = []
        var shouldFailTrash = false
        let controller = BrokenLoginItemCleanupController(
            auditProvider: { audit },
            userRoot: userRoot,
            volumesRoot: root.appendingPathComponent("Volumes"),
            moveToTrash: { url in
                if shouldFailTrash { throw CocoaError(.fileWriteNoPermission) }
                let target = trashRoot.appendingPathComponent(url.lastPathComponent)
                try FileManager.default.moveItem(at: url, to: target)
            },
            stopService: { stoppedLabels.append($0) }
        )
        controller.scan()
        let item = try #require(controller.report?.candidates.first)
        shouldFailTrash = true
        let failed = controller.remove(item)
        guard case .failed = failed else {
            Issue.record("移到废纸篓失败应返回失败")
            return
        }
        #expect(controller.report?.candidates.count == 1)
        #expect(FileManager.default.fileExists(atPath: plist.path))

        shouldFailTrash = false
        #expect(controller.remove(item) == .completed)
        #expect(stoppedLabels == ["dev.example.broken", "dev.example.broken"])
        #expect(!FileManager.default.fileExists(atPath: plist.path))
        #expect(FileManager.default.fileExists(atPath: trashRoot.appendingPathComponent("dev.example.broken.plist").path))
        #expect(controller.report?.candidates.isEmpty == true)
        #expect(controller.outcomes[item.id]?.title == "已完成")

        // 不再位于当前结果中的项被拒绝。
        let removed = controller.remove(item)
        guard case .restricted = removed else {
            Issue.record("不在当前结果中的项应受限")
            return
        }
    }

    @Test func brokenLoginViewPreviewRendersOffscreenWithoutScanning() {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let host = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 800),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        host.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: BrokenLoginItemCleanupView(preview: true))
        root.frame = CGRect(x: 0, y: 0, width: 900, height: 800)
        host.contentView = root
        root.layoutSubtreeIfNeeded()
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
    }
}
