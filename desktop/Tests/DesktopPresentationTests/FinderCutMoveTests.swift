import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor
private final class MockFinderCutMoveBackend: FinderCutMoveBackend {
    var trusted = true
    var promptCalled = false
    var startResult = true
    var interceptStarted = false
    var handler: ((FinderCutKey) -> Bool)?
    var selectionPaths: [String] = []
    var destination: String? = "/tmp/destination"
    var moveResult: Result<Int, FinderCutMoveError> = .success(1)
    var moveCalls: [([String], String)] = []
    var stopCount = 0

    func accessibilityTrusted() -> Bool { trusted }

    func requestAccessibilityPrompt() { promptCalled = true }

    func startIntercepting(handler: @escaping (FinderCutKey) -> Bool) -> Bool {
        interceptStarted = true
        self.handler = handler
        return startResult
    }

    func stopIntercepting() {
        stopCount += 1
        interceptStarted = false
        handler = nil
    }

    func finderSelectionPaths() -> [String] { selectionPaths }

    func finderDestinationPath() -> String? { destination }

    func moveItems(atPaths paths: [String], toDirectory destination: String) -> Result<Int, FinderCutMoveError> {
        moveCalls.append((paths, destination))
        return moveResult
    }
}

@MainActor
@Suite struct FinderCutMoveTests {
    private func makeDefaults() -> (suite: String, defaults: UserDefaults) {
        let suite = "ResourceManagement.F063.Controller.\(UUID())"
        return (suite, UserDefaults(suiteName: suite)!)
    }

    @Test func finderCutEnableRequiresAccessibilityAndPersistsToggle() {
        let (suite, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let backend = MockFinderCutMoveBackend()
        backend.trusted = false
        let controller = FinderCutMoveController(
            backend: backend, defaults: defaults, registerOnInit: false
        )
        #expect(controller.enable() == false)
        #expect(backend.promptCalled)
        #expect(controller.isEnabled == false)
        #expect(controller.lastError?.contains("辅助功能") == true)
        #expect(defaults.bool(forKey: "finderCutMove.enabled") == false)

        backend.trusted = true
        backend.startResult = false
        #expect(controller.enable() == false)
        #expect(controller.isEnabled == false)
        #expect(controller.lastError?.contains("监听") == true)

        backend.startResult = true
        #expect(controller.enable())
        #expect(controller.isEnabled)
        #expect(backend.interceptStarted)
        #expect(defaults.bool(forKey: "finderCutMove.enabled"))

        controller.disable()
        #expect(!controller.isEnabled)
        #expect(!backend.interceptStarted)
        #expect(backend.stopCount == 1)
        #expect(defaults.bool(forKey: "finderCutMove.enabled") == false)
    }

    @Test func finderCutCaptureAndPasteMoveAndKeepCutOnFailure() {
        let (suite, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let backend = MockFinderCutMoveBackend()
        let controller = FinderCutMoveController(
            backend: backend, defaults: defaults, registerOnInit: false
        )
        #expect(controller.enable())

        backend.selectionPaths = ["/tmp/a.txt", "/tmp/b.txt"]
        controller.captureCutSelection()
        #expect(controller.cutPaths == ["/tmp/a.txt", "/tmp/b.txt"])
        #expect(controller.notice?.contains("2") == true)

        backend.destination = "/tmp/dest"
        backend.moveResult = .success(2)
        controller.pasteCutItems()
        #expect(backend.moveCalls.count == 1)
        #expect(backend.moveCalls.first?.0 == ["/tmp/a.txt", "/tmp/b.txt"])
        #expect(backend.moveCalls.first?.1 == "/tmp/dest")
        #expect(controller.notice?.contains("已移动 2 项") == true)
        #expect(controller.cutPaths.isEmpty)

        controller.captureCutSelection()
        backend.moveResult = .failure(.destinationConflict("a.txt"))
        controller.pasteCutItems()
        #expect(controller.lastError?.contains("同名项目") == true)
        #expect(controller.cutPaths == ["/tmp/a.txt", "/tmp/b.txt"])

        backend.destination = nil
        controller.pasteCutItems()
        #expect(controller.lastError?.contains("无法确定") == true)
        #expect(controller.cutPaths.count == 2)

        backend.selectionPaths = []
        controller.captureCutSelection()
        #expect(controller.cutPaths.isEmpty)
        #expect(controller.notice?.contains("没有选中") == true)
    }

    @Test func finderCutRealMoveBackendMovesWithoutOverwritingInTempDirectory() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("finder-cut-\(UUID())", isDirectory: true)
        let sourceDir = root.appendingPathComponent("source", isDirectory: true)
        let destDir = root.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = SystemFinderCutMoveBackend()

        let source = sourceDir.appendingPathComponent("note.txt")
        let existing = destDir.appendingPathComponent("other.txt")
        try Data("note".utf8).write(to: source)
        try Data("other".utf8).write(to: existing)

        // 目标已有同名项时拒绝且不改动任何文件。
        let conflictSource = sourceDir.appendingPathComponent("other.txt")
        try Data("conflict".utf8).write(to: conflictSource)
        let conflict = backend.moveItems(atPaths: [source.path, conflictSource.path], toDirectory: destDir.path)
        #expect(conflict == .failure(.destinationConflict("other.txt")))
        #expect(FileManager.default.fileExists(atPath: source.path))
        #expect(FileManager.default.fileExists(atPath: conflictSource.path))
        #expect(try Data(contentsOf: existing) == Data("other".utf8))

        // 正常移动且不覆盖已有文件。
        let moved = backend.moveItems(atPaths: [source.path], toDirectory: destDir.path)
        #expect(moved == .success(1))
        #expect(!FileManager.default.fileExists(atPath: source.path))
        #expect(try Data(contentsOf: destDir.appendingPathComponent("note.txt")) == Data("note".utf8))

        // 同在目标文件夹时返回移动 0 项。
        let sameFolder = backend.moveItems(
            atPaths: [destDir.appendingPathComponent("note.txt").path],
            toDirectory: destDir.path
        )
        #expect(sameFolder == .success(0))

        // 受保护位置与缺失文件被拒绝。
        #expect(backend.moveItems(atPaths: ["/"], toDirectory: destDir.path) == .failure(.protectedSource("/")))
        let missing = sourceDir.appendingPathComponent("missing.txt")
        #expect(backend.moveItems(atPaths: [missing.path], toDirectory: destDir.path)
            == .failure(.missingSource("missing.txt")))
    }

    @Test func finderCutSettingPreviewRendersOffscreenWithoutInstallingTap() {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let host = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 1000),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        host.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: FinderCutMoveSettingsView(preview: true))
        root.frame = CGRect(x: 0, y: 0, width: 900, height: 1000)
        host.contentView = root
        root.layoutSubtreeIfNeeded()
        defer { host.contentView = nil }
        #expect(!host.isVisible && !NSApp.isActive)
    }
}
