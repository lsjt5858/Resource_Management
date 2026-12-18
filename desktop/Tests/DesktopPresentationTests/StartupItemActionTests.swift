import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor
private final class MockStartupItemActionBackend: StartupItemActionBackend {
    var outcomes: [StartupItemAction: StartupItemActionOutcome] = [:]
    var calls: [(StartupItemAction, String)] = []

    func disable(item: StartupItem) -> StartupItemActionOutcome {
        calls.append((.disable, item.id))
        return outcomes[.disable] ?? .completed
    }

    func enable(item: StartupItem) -> StartupItemActionOutcome {
        calls.append((.enable, item.id))
        return outcomes[.enable] ?? .completed
    }

    func remove(item: StartupItem) -> StartupItemActionOutcome {
        calls.append((.remove, item.id))
        return outcomes[.remove] ?? .completed
    }
}

@MainActor
@Suite struct StartupItemActionTests {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("startup-actions-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func makeItem(
        domain: StartupDomain = .userAgent,
        label: String? = "dev.example.agent",
        path: String,
        state: StartupItemState = .configPresent
    ) -> StartupItem {
        StartupItem(
            id: "\(domain.rawValue):\(path)",
            domain: domain,
            label: label,
            fileName: URL(fileURLWithPath: path).lastPathComponent,
            plistPath: path,
            state: state,
            running: .unverified
        )
    }

    @Test func startupItemEligibilityAllowsOnlyValidUserAgentConfigs() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = StartupItemActionController(
            backend: MockStartupItemActionBackend(),
            userRoot: root
        )
        let validPath = root.appendingPathComponent("dev.example.agent.plist").path
        let allowed = makeItem(path: validPath)
        #expect(controller.eligibility(for: allowed).isAllowed)

        let localAgent = makeItem(domain: .localAgent, path: validPath)
        let localDaemon = makeItem(domain: .localDaemon, path: validPath)
        #expect(!controller.eligibility(for: localAgent).isAllowed)
        #expect(!controller.eligibility(for: localDaemon).isAllowed)

        let malformed = makeItem(path: validPath, state: .malformedPlist)
        let missingLabel = makeItem(label: nil, path: validPath)
        let emptyLabel = makeItem(label: "", path: validPath)
        let slashLabel = makeItem(label: "dev/agent", path: validPath)
        let outside = makeItem(path: "/tmp/other.plist")
        let traversal = makeItem(path: root.path + "/../other.plist")
        let nonPlist = makeItem(path: root.appendingPathComponent("agent.txt").path)
        for item in [malformed, missingLabel, emptyLabel, slashLabel, outside, traversal, nonPlist] {
            #expect(!controller.eligibility(for: item).isAllowed)
        }
    }

    @Test func startupItemActionsCallBackendAndStoreOutcomes() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = MockStartupItemActionBackend()
        backend.outcomes[.remove] = .failed("无法移到废纸篓，请检查文件权限。")
        let controller = StartupItemActionController(backend: backend, userRoot: root)
        let allowedPath = root.appendingPathComponent("dev.example.agent.plist").path
        let allowed = makeItem(path: allowedPath)

        #expect(controller.perform(.disable, on: allowed) == .completed)
        #expect(controller.perform(.enable, on: allowed) == .completed)
        #expect(
            controller.perform(.remove, on: allowed)
                == .failed("无法移到废纸篓，请检查文件权限。")
        )
        #expect(backend.calls.map(\.0) == [.disable, .enable, .remove])
        #expect(controller.outcome(for: allowed)?.title.contains("失败") == true)

        let restricted = makeItem(domain: .localDaemon, path: allowedPath)
        let outcome = controller.perform(.disable, on: restricted)
        guard case .restricted = outcome else {
            Issue.record("受限启动项应返回受限结果")
            return
        }
        #expect(backend.calls.count == 3)
        #expect(controller.outcomes.count == 2)
        controller.reset()
        #expect(controller.outcomes.isEmpty)
    }

    @Test func startupItemProcessBackendRefusesMissingAndSymlinkFiles() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = ProcessStartupItemActionBackend()

        let missingPath = root.appendingPathComponent("missing.plist").path
        let missing = makeItem(path: missingPath)
        guard case .failed = backend.disable(item: missing),
              case .failed = backend.enable(item: missing),
              case .failed = backend.remove(item: missing) else {
            Issue.record("缺失配置文件不应进入 launchctl 或废纸篓操作")
            return
        }

        let target = root.appendingPathComponent("target.plist")
        try Data("x".utf8).write(to: target)
        let link = root.appendingPathComponent("link.plist")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let symlinkItem = makeItem(path: link.path)
        guard case .failed = backend.disable(item: symlinkItem),
              case .failed = backend.enable(item: symlinkItem),
              case .failed = backend.remove(item: symlinkItem) else {
            Issue.record("符号链接不应作为启动项被操作")
            return
        }
        #expect(FileManager.default.fileExists(atPath: target.path))
        #expect(FileManager.default.fileExists(atPath: link.path))
    }

    @Test func startupInventoryPreviewShowsManagementColumnOffscreen() throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let page = StartupInventoryPage(preview: true, scenario: .result)
        let host = NSHostingView(rootView: page.frame(width: 1000, height: 700))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1000, height: 700),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        defer { window.contentView = nil }
        #expect(!window.isVisible && !NSApp.isActive)
        #expect(page.sample?.items.count == 3)

        let sampleRoot = StartupInventoryPage.sampleRoot(.userAgent)
        let controller = StartupItemActionController(
            backend: MockStartupItemActionBackend(),
            userRoot: URL(fileURLWithPath: sampleRoot)
        )
        let userItem = try #require(page.sample?.items.first { $0.domain == .userAgent })
        let localAgent = try #require(page.sample?.items.first { $0.domain == .localAgent })
        #expect(controller.eligibility(for: userItem).isAllowed)
        #expect(!controller.eligibility(for: localAgent).isAllowed)
    }
}
