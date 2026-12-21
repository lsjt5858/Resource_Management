import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceManagement

@MainActor private final class MockHardwareHelperInstallerBackend: HardwareHelperInstallerBackend {
    let sourcePath = "/tmp/source-helper"
    let targetPath = "/usr/local/libexec/mole-hardware-helper"
    var installed = false
    var restoreResult = true
    var installResult: HardwareHelperInstallOutcome = .completed("已安装硬件助手。")
    var removeResult: HardwareHelperInstallOutcome = .completed("已移除硬件助手。")
    var restoreCalls = 0
    var installCalls = 0
    var removeCalls = 0

    func isInstalled() -> Bool { installed }
    func restoreSystemDefaults() -> Bool {
        restoreCalls += 1
        return restoreResult
    }
    func install() -> HardwareHelperInstallOutcome {
        installCalls += 1
        if case .completed = installResult { installed = true }
        return installResult
    }
    func remove() -> HardwareHelperInstallOutcome {
        removeCalls += 1
        if case .completed = removeResult { installed = false }
        return removeResult
    }
}

@MainActor @Suite struct HardwareHelperInstallTests {
    @Test func helperInstallerRequiresConfirmationRestoresBeforeReinstallAndRemove() {
        let backend = MockHardwareHelperInstallerBackend()
        let controller = HardwareHelperInstallerController(backend: backend)
        controller.refresh()
        #expect(!controller.isInstalled)

        let unconfirmed = controller.install(confirmed: false)
        #expect(unconfirmed.title.contains("确认"))
        #expect(backend.installCalls == 0)

        #expect(controller.install(confirmed: true) == .completed("已安装硬件助手。"))
        #expect(backend.installCalls == 1)
        #expect(backend.restoreCalls == 0)
        #expect(controller.isInstalled)

        #expect(controller.install(confirmed: true) == .completed("已安装硬件助手。"))
        #expect(backend.restoreCalls == 1)
        #expect(backend.installCalls == 2)

        #expect(controller.remove(confirmed: true) == .completed("已移除硬件助手。"))
        #expect(backend.restoreCalls == 2)
        #expect(backend.removeCalls == 1)
        #expect(!controller.isInstalled)
    }

    @Test func helperInstallerBlocksWhenRestoreFailsAndReportsFailure() {
        let backend = MockHardwareHelperInstallerBackend()
        backend.installed = true
        backend.restoreResult = false
        let controller = HardwareHelperInstallerController(backend: backend)
        controller.refresh()
        let blockedInstall = controller.install(confirmed: true)
        #expect(blockedInstall.title.contains("阻止重装"))
        #expect(backend.installCalls == 0)
        let blockedRemove = controller.remove(confirmed: true)
        #expect(blockedRemove.title.contains("阻止移除"))
        #expect(backend.removeCalls == 0)

        backend.restoreResult = true
        backend.removeResult = .failed("移除硬件助手失败，可能已取消管理员授权。")
        let failed = controller.remove(confirmed: true)
        #expect(failed.title.contains("失败"))
        #expect(backend.removeCalls == 1)
    }

    @Test func helperInstallerBackendUsesFixedAdminCommandsAndRequiresSource() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("helper-install-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("mole-hardware-helper")
        let target = root.appendingPathComponent("target-helper")
        try Data("#!/bin/sh\n".utf8).write(to: source)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: source.path)

        var commands: [(String, [String])] = []
        let backend = ProcessHardwareHelperInstallerBackend(
            sourcePath: source.path,
            targetPath: target.path,
            runner: { executable, arguments in
                commands.append((executable, arguments))
                return (0, "")
            },
            restoreHandler: { true }
        )
        #expect(backend.restoreSystemDefaults())
        #expect(backend.install() == .completed("已安装硬件助手。"))
        #expect(commands.count == 1)
        #expect(commands.first?.0 == "/usr/bin/osascript")
        #expect(commands.first?.1.first == "-e")
        #expect(commands.first?.1.last?.contains("/usr/bin/install -d -m 755 /usr/local/libexec") == true)
        #expect(commands.first?.1.last?.contains(source.path) == true)
        #expect(commands.first?.1.last?.contains(target.path) == true)
        #expect(commands.first?.1.last?.contains("with administrator privileges") == true)

        #expect(backend.remove() == .completed("已移除硬件助手。"))
        #expect(commands.count == 2)
        #expect(commands.last?.1.last?.contains("/bin/rm -f") == true)
        #expect(commands.last?.1.last?.contains(target.path) == true)

        var missingCommands = 0
        let missing = ProcessHardwareHelperInstallerBackend(
            sourcePath: root.appendingPathComponent("missing").path,
            targetPath: target.path,
            runner: { _, _ in
                missingCommands += 1
                return (0, "")
            },
            restoreHandler: { true }
        )
        #expect(missing.install().title.contains("失败"))
        #expect(missingCommands == 0)
    }

    @Test func helperInstallerPreviewRendersOffscreenWithoutAdminPrompt() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let view = HardwareHelperInstallView(preview: true)
        let host = NSHostingView(rootView: view
            .environment(\.colorScheme, .dark)
            .frame(width: 640, height: 260)
            .background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 260),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        #expect(!window.isVisible && !app.isActive)
    }
}
