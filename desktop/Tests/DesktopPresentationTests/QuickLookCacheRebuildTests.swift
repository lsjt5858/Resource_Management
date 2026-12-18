import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceManagement

@MainActor
private final class MockQuickLookCacheBackend: QuickLookCacheRebuildBackend {
    var outcomes: [QuickLookCacheRebuildController.Action: QuickLookCacheRebuildController.Outcome] = [:]
    var calls: [QuickLookCacheRebuildController.Action] = []

    func rebuildThumbnails() -> QuickLookCacheRebuildController.Outcome {
        calls.append(.thumbnails)
        return outcomes[.thumbnails] ?? .completed
    }

    func rebuildIcons() -> QuickLookCacheRebuildController.Outcome {
        calls.append(.icons)
        return outcomes[.icons] ?? .completed
    }
}

@MainActor
@Suite struct QuickLookCacheRebuildTests {
    @Test func quickLookRebuildControllerRunsActionsAndStoresOutcomes() {
        let backend = MockQuickLookCacheBackend()
        backend.outcomes[.icons] = .skipped("未发现图标服务缓存")
        let controller = QuickLookCacheRebuildController(backend: backend)

        #expect(controller.run(.thumbnails) == .completed)
        #expect(controller.run(.icons) == .skipped("未发现图标服务缓存"))
        #expect(backend.calls == [.thumbnails, .icons])
        #expect(controller.outcome(for: .thumbnails)?.title == "已完成")
        #expect(controller.outcome(for: .icons)?.title.contains("跳过") == true)
        controller.reset()
        #expect(controller.outcomes.isEmpty)
    }

    @Test func quickLookRebuildProcessBackendTrashesFixedCachesAndRunsFixedCommands() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("quicklook-rebuild-\(UUID())", isDirectory: true)
        let cacheRoot = root.appendingPathComponent("Library/Caches", isDirectory: true)
        let trashRoot = root.appendingPathComponent("Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: trashRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let thumbnail = cacheRoot.appendingPathComponent("com.apple.QuickLook.thumbnailcache", isDirectory: true)
        let iconStore = cacheRoot.appendingPathComponent("com.apple.iconservices.store", isDirectory: true)
        let iconCache = cacheRoot.appendingPathComponent("com.apple.iconservices", isDirectory: true)
        for dir in [thumbnail, iconStore, iconCache] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("cache".utf8).write(to: dir.appendingPathComponent("item.bin"))
        }

        var commands: [(String, [String])] = []
        var trashCount = 0
        let backend = ProcessQuickLookCacheRebuildBackend(
            home: root,
            runner: { executable, arguments in
                commands.append((executable, arguments))
                return (0, "")
            },
            trashItem: { url in
                trashCount += 1
                let target = trashRoot.appendingPathComponent("\(trashCount)-\(url.lastPathComponent)")
                try FileManager.default.moveItem(at: url, to: target)
            }
        )

        #expect(backend.rebuildThumbnails() == .completed)
        #expect(!FileManager.default.fileExists(atPath: thumbnail.path))
        #expect(commands.count == 2)
        #expect(commands[0].0 == "/usr/bin/qlmanage")
        #expect(commands[0].1 == ["-r", "cache"])
        #expect(commands[1].1 == ["-r"])

        #expect(backend.rebuildIcons() == .completed)
        #expect(!FileManager.default.fileExists(atPath: iconStore.path))
        #expect(!FileManager.default.fileExists(atPath: iconCache.path))
        #expect(commands.count == 3)
        #expect(commands[2].0 == "/usr/bin/killall")
        #expect(commands[2].1 == ["Dock"])

        // 图标缓存不存在时跳过且不调用 killall。
        commands.removeAll()
        #expect(backend.rebuildIcons() == .skipped("未发现图标服务缓存"))
        #expect(commands.isEmpty)
    }

    @Test func quickLookRebuildProcessBackendRefusesSymlinksAndReportsCommandFailure() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("quicklook-rebuild-fail-\(UUID())", isDirectory: true)
        let cacheRoot = root.appendingPathComponent("Library/Caches", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let realTarget = root.appendingPathComponent("target.store", isDirectory: true)
        try FileManager.default.createDirectory(at: realTarget, withIntermediateDirectories: true)
        let link = cacheRoot.appendingPathComponent("com.apple.iconservices.store")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: realTarget)
        var commands: [(String, [String])] = []
        let backend = ProcessQuickLookCacheRebuildBackend(
            home: root,
            runner: { executable, arguments in
                commands.append((executable, arguments))
                return (1, "failed")
            },
            trashItem: { url in try FileManager.default.removeItem(at: url) }
        )
        guard case .failed(let symlinkReason) = backend.rebuildIcons() else {
            Issue.record("图标缓存符号链接应被拒绝")
            return
        }
        #expect(symlinkReason.contains("符号链接"))
        #expect(FileManager.default.fileExists(atPath: link.path))
        #expect(commands.isEmpty)

        guard case .failed(let reason) = backend.rebuildThumbnails() else {
            Issue.record("qlmanage 失败应返回失败")
            return
        }
        #expect(reason.contains("快速查看缓存"))
        #expect(commands.count == 1)
        #expect(commands.first?.1 == ["-r", "cache"])
    }

    @Test func quickLookCacheViewPreviewRendersOffscreenWithoutRunningRebuild() {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let host = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 800),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        host.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: QuickLookCacheView(preview: true))
        root.frame = CGRect(x: 0, y: 0, width: 900, height: 800)
        host.contentView = root
        root.layoutSubtreeIfNeeded()
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
    }
}
