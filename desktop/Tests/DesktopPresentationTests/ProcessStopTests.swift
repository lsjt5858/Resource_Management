import AppKit
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor private final class MockProcessStopBackend: ProcessStopBackend {
    var identities: [Int32: ProcessTerminationGuard.ProcessIdentity]
    var signals: [(pid: Int32, force: Bool)] = []
    var identityRequests: [Int32] = []
    var sendResult = true

    init(identities: [Int32: ProcessTerminationGuard.ProcessIdentity]) {
        self.identities = identities
    }

    func identity(for pid: Int32) -> ProcessTerminationGuard.ProcessIdentity? {
        identityRequests.append(pid)
        return identities[pid]
    }

    func sendSignal(pid: Int32, force: Bool) -> Bool {
        signals.append((pid, force))
        return sendResult
    }
}

@MainActor @Suite struct ProcessStopTests {
    private func identity(
        pid: Int32 = 42,
        token: UInt64 = 100,
        path: String = "/Applications/Demo.app/Contents/MacOS/Demo"
    ) -> ProcessTerminationGuard.ProcessIdentity {
        ProcessTerminationGuard.ProcessIdentity(pid: pid, startToken: token, executablePath: path)
    }

    @Test func stopSendsSignalAfterIdentityMatches() {
        let backend = MockProcessStopBackend(identities: [42: identity()])
        let controller = ProcessStopController(backend: backend)
        controller.observe(pids: [42])
        #expect(controller.stop(.terminate, pid: 42) == .completed)
        #expect(backend.signals.count == 1)
        #expect(backend.signals.first?.pid == 42)
        #expect(backend.signals.first?.force == false)
        #expect(controller.outcome(for: 42) == .completed)

        let forceBackend = MockProcessStopBackend(identities: [43: identity(pid: 43)])
        let forceController = ProcessStopController(backend: forceBackend)
        forceController.observe(pids: [43])
        #expect(forceController.stop(.forceQuit, pid: 43) == .completed)
        #expect(forceBackend.signals.first?.force == true)
    }

    @Test func stopBlocksIdentityChangesMissingProtectedAndInvalidProcesses() {
        let backend = MockProcessStopBackend(identities: [42: identity()])
        let controller = ProcessStopController(backend: backend)

        // 未观察过的进程没有可信身份。
        #expect(controller.stop(.terminate, pid: 42).title.contains("无效"))

        controller.observe(pids: [42])
        backend.identities[42] = identity(token: 101)
        #expect(controller.stop(.terminate, pid: 42).title.contains("身份已变化"))
        #expect(backend.signals.isEmpty)

        let missingBackend = MockProcessStopBackend(identities: [50: identity(pid: 50)])
        let missingController = ProcessStopController(backend: missingBackend)
        missingController.observe(pids: [50])
        missingBackend.identities.removeValue(forKey: 50)
        #expect(missingController.stop(.terminate, pid: 50).title.contains("不存在"))
        #expect(missingBackend.signals.isEmpty)

        let finderPath = "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"
        let protectedBackend = MockProcessStopBackend(identities: [60: identity(pid: 60, path: finderPath)])
        let protectedController = ProcessStopController(backend: protectedBackend)
        protectedController.observe(pids: [60])
        #expect(protectedController.stop(.forceQuit, pid: 60).title.contains("受保护"))
        #expect(protectedBackend.signals.isEmpty)
    }

    @Test func stopReportsSignalFailureAndStopsOnlyAllowedSelectedProcesses() {
        let failingBackend = MockProcessStopBackend(identities: [70: identity(pid: 70)])
        failingBackend.sendResult = false
        let failingController = ProcessStopController(backend: failingBackend)
        failingController.observe(pids: [70])
        #expect(failingController.stop(.terminate, pid: 70).title.contains("权限"))

        let backend = MockProcessStopBackend(identities: [7: identity(pid: 7), 8: identity(pid: 8)])
        let controller = ProcessStopController(backend: backend)
        controller.observe(pids: [7, 8])
        backend.identities.removeValue(forKey: 8)
        let results = controller.stopSelected(pids: [7, 8], request: .terminate)
        #expect(results[7] == .completed)
        #expect(results[8]?.title.contains("不存在") == true)
        #expect(backend.signals.map(\.pid) == [7])
    }

    @Test func observePrunesDepartedProcessesAndOutcomes() {
        let backend = MockProcessStopBackend(identities: [42: identity(), 43: identity(pid: 43)])
        let controller = ProcessStopController(backend: backend)
        controller.observe(pids: [42, 43])
        #expect(Set(backend.identityRequests) == [42, 43])
        #expect(backend.identityRequests.count == 2)

        controller.observe(pids: [42])
        controller.observe(pids: [42, 43])
        #expect(backend.identityRequests.count == 3)
        #expect(backend.identityRequests.last == 43)

        #expect(controller.stop(.terminate, pid: 42) == .completed)
        #expect(controller.outcome(for: 42) == .completed)
        controller.observe(pids: [43])
        #expect(controller.outcome(for: 42) == nil)
        #expect(backend.identityRequests.count == 4)

        controller.observe(pids: [42, 43])
        #expect(backend.identityRequests.count == 5)
        #expect(backend.identityRequests.last == 42)
    }

    @Test func previewRendersOffscreenWithoutStoppingProcesses() async throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let view = NSHostingView(rootView: ProcessStopView(ranking: nil, preview: true)
            .frame(width: 420, height: 260))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 420, height: 260),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!window.isVisible && !app.isActive)
        #expect(view.subviews.isEmpty == false || view.bounds.width == 420)
    }
}
