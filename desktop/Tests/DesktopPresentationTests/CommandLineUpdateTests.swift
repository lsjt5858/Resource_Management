import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceManagement

@MainActor
private final class MockCommandLineUpdateBackend: CommandLineUpdateBackend {
    var detectResult: Result<[CommandLineUpdateItem], CommandLineUpdateError> = .success([])
    var runningNames: Set<String> = []
    var upgradeResults: [String: CommandLineUpdateOutcome] = [:]
    var detectCount = 0
    var upgradeCalls: [String] = []

    func detectOutdated() async -> Result<[CommandLineUpdateItem], CommandLineUpdateError> {
        detectCount += 1
        return detectResult
    }

    func isRunning(_ item: CommandLineUpdateItem) -> Bool {
        runningNames.contains(item.name)
    }

    func upgrade(_ item: CommandLineUpdateItem) async -> CommandLineUpdateOutcome {
        upgradeCalls.append(item.name)
        return upgradeResults[item.name] ?? .completed
    }
}

@MainActor
@Suite struct CommandLineUpdateTests {
    @Test func commandLineUpdateRefreshQueueAndRetryFailed() async {
        let git = CommandLineUpdateItem(name: "git", installedVersions: ["2.42.0"], currentVersion: "2.44.0")
        let jq = CommandLineUpdateItem(name: "jq", installedVersions: ["1.7"], currentVersion: "1.7.1")
        let backend = MockCommandLineUpdateBackend()
        backend.detectResult = .success([jq, git])
        backend.upgradeResults = ["git": .completed, "jq": .failed("升级 jq 失败，请稍后重试。")]
        let controller = CommandLineUpdateController(backend: backend)

        await controller.refresh()
        #expect(backend.detectCount == 1)
        #expect(controller.items.map(\.name) == ["jq", "git"])
        #expect(controller.lastMessage == nil)
        controller.selectAll()
        #expect(controller.selected == ["git", "jq"])

        await controller.upgradeSelected()
        #expect(backend.upgradeCalls == ["jq", "git"])
        #expect(controller.items.map(\.name) == ["jq"])
        #expect(controller.outcome(for: jq) == .failed("升级 jq 失败，请稍后重试。"))
        #expect(controller.lastMessage?.contains("部分更新未完成") == true)
        #expect(controller.selected == ["jq"])

        backend.upgradeResults["jq"] = .completed
        await controller.retryFailed()
        #expect(backend.upgradeCalls == ["jq", "git", "jq"])
        #expect(controller.items.isEmpty)
        #expect(controller.lastMessage == nil)
    }

    @Test func commandLineUpdateBlocksRunningToolAndHandlesRefreshFailure() async {
        let git = CommandLineUpdateItem(name: "git", installedVersions: ["2.42.0"], currentVersion: "2.44.0")
        let backend = MockCommandLineUpdateBackend()
        backend.detectResult = .success([git])
        backend.runningNames = ["git"]
        let controller = CommandLineUpdateController(backend: backend)
        await controller.refresh()
        #expect(controller.items == [git])

        let blocked = await controller.upgrade(git)
        guard case .blocked(let reason) = blocked else {
            Issue.record("运行中的工具应阻止升级")
            return
        }
        #expect(reason.contains("先退出 git"))
        #expect(backend.upgradeCalls.isEmpty)
        #expect(controller.items == [git])

        backend.runningNames = []
        #expect(await controller.upgrade(git) == .completed)
        #expect(backend.upgradeCalls == ["git"])
        #expect(controller.items.isEmpty)

        backend.detectResult = .failure(.brewUnavailable)
        await controller.refresh()
        #expect(controller.lastMessage?.contains("未找到 Homebrew") == true)
        #expect(controller.items.isEmpty)
    }

    @Test func detectionExplainsRenamedFormulaWithoutReplayingStderr() async {
        let backend = HomebrewCommandLineUpdateBackend(brewCandidates: ["/bin/echo"]) { _, args in
            #expect(args == ["outdated", "--json=v2", "--formula"])
            return BrewCommandResult(status: 1, stdout: Data(),
                stderr: "Error: Formula whisper-cpp was renamed to whisper.cpp.\n/private/test-user/secret-path")
        }
        let controller = CommandLineUpdateController(backend: backend)
        await controller.refresh()
        #expect(controller.lastMessage?.contains("迁移") == true)
        #expect(controller.lastMessage?.contains("secret-path") == false)
        #expect(HomebrewCommandLineUpdateBackend.parseOutdated(Data("{}".utf8)) == .failure(.invalidJSON))
    }

    @Test func homebrewBackendParsesOutdatedJSONAndRunsFixedArguments() async {
        let fixture = """
        {"formulae":[{"name":"jq","installed_versions":["1.7"],"current_version":"1.7.1"},{"name":"git","installed_versions":["2.42.0"],"current_version":"2.44.0"}],"casks":[]}
        """.data(using: .utf8)!
        var calls: [(String, [String])] = []
        let backend = HomebrewCommandLineUpdateBackend(
            brewCandidates: ["/bin/echo", "/nonexistent/brew"],
            runner: { executable, arguments in
                calls.append((executable, arguments))
                return BrewCommandResult(status: 0, stdout: fixture, stderr: "")
            }
        )
        let result = await backend.detectOutdated()
        guard case .success(let items) = result else {
            Issue.record("fixture 应解析成功")
            return
        }
        #expect(items.map(\.name) == ["git", "jq"])
        #expect(items.first?.installedDescription == "2.42.0")
        #expect(items.first?.currentVersion == "2.44.0")
        #expect(calls.first?.0 == "/bin/echo")
        #expect(calls.first?.1 == ["outdated", "--json=v2", "--formula"])

        #expect(await backend.upgrade(CommandLineUpdateItem(name: "git", installedVersions: [], currentVersion: "")) == .completed)
        #expect(calls.last?.1 == ["upgrade", "git"])
        guard case .failed = await backend.upgrade(CommandLineUpdateItem(name: "-bad", installedVersions: [], currentVersion: "")) else {
            Issue.record("非法 formula 名称应被拒绝")
            return
        }
        #expect(calls.count == 2)

        let invalid = HomebrewCommandLineUpdateBackend(
            brewCandidates: ["/bin/echo"],
            runner: { _, _ in BrewCommandResult(status: 0, stdout: Data("not json".utf8), stderr: "") }
        )
        guard case .failure(.invalidJSON) = await invalid.detectOutdated() else {
            Issue.record("非法 JSON 应报错")
            return
        }
        let missing = HomebrewCommandLineUpdateBackend(
            brewCandidates: ["/nonexistent/brew"],
            runner: { _, _ in nil }
        )
        guard case .failure(.brewUnavailable) = await missing.detectOutdated() else {
            Issue.record("缺失 brew 应报不可用")
            return
        }
    }

    @Test func commandLineUpdatePreviewRendersOffscreenWithoutRunningBrew() {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let host = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 960, height: 700),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        host.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: CommandLineUpdateView(preview: true))
        root.frame = CGRect(x: 0, y: 0, width: 960, height: 700)
        host.contentView = root
        root.layoutSubtreeIfNeeded()
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
    }
}
