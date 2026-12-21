import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor @Suite struct CleanupSelectionTests {
    private func makeHome() throws -> (root: URL, home: URL, trash: URL) {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("cleanup-selection-\(UUID())", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let trash = root.appendingPathComponent("trash", isDirectory: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Documents", isDirectory: true),
                                                withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".Trash", isDirectory: true),
                                                withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        return (root, home, trash)
    }

    private func makeController(home: URL, trash: URL) -> (CleanupSelectionController, () -> Int) {
        var trashCount = 0
        let backend = ProcessCleanupSelectionBackend(
            home: home,
            trashItem: { url in
                trashCount += 1
                let destination = trash.appendingPathComponent("\(trashCount)-\(url.lastPathComponent)")
                try FileManager.default.moveItem(at: url, to: destination)
            },
            permanentlyDelete: { url in
                try FileManager.default.removeItem(at: url)
            }
        )
        return (CleanupSelectionController(backend: backend), { trashCount })
    }

    @Test func cleanupSelectionMovesHomeTargetsToTrashAndKeepsTrashItems() throws {
        let (root, home, trash) = try makeHome()
        defer { try? FileManager.default.removeItem(at: root) }
        let oldFile = home.appendingPathComponent("Documents/old.bin")
        try Data("old".utf8).write(to: oldFile)
        let (controller, trashCount) = makeController(home: home, trash: trash)
        let target = controller.target(name: "old.bin", path: oldFile.path)
        #expect(!target.isInTrash)

        let outcomes = controller.execute(targets: [target], confirmed: true)
        #expect(outcomes[target.id] == .movedToTrash)
        #expect(!FileManager.default.fileExists(atPath: oldFile.path))
        #expect(trashCount() == 1)

        let trashFile = home.appendingPathComponent(".Trash/old-copy.bin")
        try Data("copy".utf8).write(to: trashFile)
        let trashTarget = controller.target(name: "old-copy.bin", path: trashFile.path)
        #expect(trashTarget.isInTrash)
        let keepOutcomes = controller.execute(targets: [trashTarget], confirmed: true)
        #expect(keepOutcomes[trashTarget.id] == .keptInTrash)
        #expect(FileManager.default.fileExists(atPath: trashFile.path))
        #expect(trashCount() == 1)
    }

    @Test func cleanupSelectionRequiresSeparatePermanentConfirmationAndRejectsUnsafeTargets() throws {
        let (root, home, trash) = try makeHome()
        defer { try? FileManager.default.removeItem(at: root) }
        let (controller, trashCount) = makeController(home: home, trash: trash)

        let trashFile = home.appendingPathComponent(".Trash/old-copy.bin")
        try Data("copy".utf8).write(to: trashFile)
        let trashTarget = controller.target(name: "old-copy.bin", path: trashFile.path)
        let noConfirm = controller.execute(
            targets: [trashTarget],
            confirmed: true,
            permanentDeleteIDs: [trashTarget.id],
            permanentDeleteConfirmed: false
        )
        #expect(noConfirm[trashTarget.id]?.title.contains("独立") == true)
        #expect(FileManager.default.fileExists(atPath: trashFile.path))

        let deleted = controller.execute(
            targets: [trashTarget],
            confirmed: true,
            permanentDeleteIDs: [trashTarget.id],
            permanentDeleteConfirmed: true
        )
        #expect(deleted[trashTarget.id] == .permanentlyDeleted)
        #expect(!FileManager.default.fileExists(atPath: trashFile.path))

        let outside = controller.target(name: "outside.bin", path: "/tmp/outside.bin")
        let outsideOutcome = controller.execute(targets: [outside], confirmed: true)
        #expect(outsideOutcome[outside.id]?.title.contains("合法") == true)
        #expect(trashCount() == 0)

        let unconfirmedFile = home.appendingPathComponent("Documents/keep.bin")
        try Data("keep".utf8).write(to: unconfirmedFile)
        let unconfirmedTarget = controller.target(name: "keep.bin", path: unconfirmedFile.path)
        let unconfirmedOutcome = controller.execute(targets: [unconfirmedTarget], confirmed: false)
        #expect(unconfirmedOutcome[unconfirmedTarget.id]?.title.contains("确认") == true)
        #expect(FileManager.default.fileExists(atPath: unconfirmedFile.path))
    }

    @Test func cleanupSelectionBlocksSymlinkEscapeAndDuplicatePlan() throws {
        let (root, home, trash) = try makeHome()
        defer { try? FileManager.default.removeItem(at: root) }
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let secret = outside.appendingPathComponent("secret.bin")
        try Data("secret".utf8).write(to: secret)
        let link = home.appendingPathComponent("Documents/link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let (controller, trashCount) = makeController(home: home, trash: trash)
        let escaped = controller.target(name: "secret.bin", path: link.appendingPathComponent("secret.bin").path)
        let escapedOutcome = controller.execute(targets: [escaped], confirmed: true)
        #expect(escapedOutcome[escaped.id]?.title.contains("不安全") == true)
        #expect(FileManager.default.fileExists(atPath: secret.path))
        #expect(trashCount() == 0)

        let file = home.appendingPathComponent("Documents/dup.bin")
        try Data("dup".utf8).write(to: file)
        let target = controller.target(name: "dup.bin", path: file.path)
        let plan = controller.plan(for: [target, target], confirmed: true)
        #expect(!plan.canProceed)
        #expect(plan.items.contains { $0.issues.contains(.duplicateTarget("Documents/dup.bin")) })
        let duplicateOutcome = controller.execute(targets: [target, target], confirmed: true)
        #expect(duplicateOutcome[target.id]?.title.contains("重复") == true)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(trashCount() == 0)

        let (root2, home2, trash2) = try makeHome()
        defer { try? FileManager.default.removeItem(at: root2) }
        let outsideTrash = root2.appendingPathComponent("outside-trash", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideTrash, withIntermediateDirectories: true)
        let victim = outsideTrash.appendingPathComponent("victim.bin")
        try Data("victim".utf8).write(to: victim)
        let trashDir = home2.appendingPathComponent(".Trash")
        try FileManager.default.removeItem(at: trashDir)
        try FileManager.default.createSymbolicLink(at: trashDir, withDestinationURL: outsideTrash)
        let (controller2, trashCount2) = makeController(home: home2, trash: trash2)
        let victimTarget = controller2.target(name: "victim.bin", path: trashDir.appendingPathComponent("victim.bin").path)
        let symlinkTrashOutcome = controller2.execute(
            targets: [victimTarget],
            confirmed: true,
            permanentDeleteIDs: [victimTarget.id],
            permanentDeleteConfirmed: true
        )
        #expect(symlinkTrashOutcome[victimTarget.id]?.title.contains("不安全") == true)
        #expect(FileManager.default.fileExists(atPath: victim.path))
        #expect(trashCount2() == 0)
    }

    @Test func cleanupSelectionPreviewRendersOffscreenWithoutTouchingFiles() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let view = CleanupSelectionView(files: [], preview: true)
        let host = NSHostingView(rootView: view.frame(width: 600, height: 320))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 320),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!window.isVisible && !app.isActive)
    }
}
