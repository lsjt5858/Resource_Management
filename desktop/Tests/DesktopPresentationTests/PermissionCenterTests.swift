import Foundation
import Testing
@testable import ResourceManagement

@MainActor private final class MockPermissionBackend: PermissionCenterBackend {
    var states: [PermissionScopeF074: PermissionState] = [:]
    var promptResult = false
    var openResult = true
    var promptCalls = 0
    var openCalls: [PermissionScopeF074] = []
    func status(for scope: PermissionScopeF074) -> PermissionState { states[scope] ?? .unknown }
    func requestAccessibilityPrompt() -> Bool { promptCalls += 1; return promptResult }
    func openSystemSettings(for scope: PermissionScopeF074) -> Bool { openCalls.append(scope); return openResult }
}

@MainActor @Suite struct PermissionCenterTests {
    @Test func permissionCenterRefreshesAllFiveScopes() {
        let backend = MockPermissionBackend()
        backend.states = [.accessibility: .granted, .fullDiskAccess: .denied, .finderAutomation: .notDetermined]
        let controller = PermissionCenterController(backend: backend)
        controller.refresh()
        #expect(controller.state(for: .accessibility) == .granted)
        #expect(controller.state(for: .fullDiskAccess) == .denied)
        #expect(controller.state(for: .finderAutomation) == .notDetermined)
        #expect(controller.state(for: .appManagement) == .unknown)
        #expect(controller.state(for: .administrator) == .unknown)
        #expect(controller.states.count == 5)
    }

    @Test func permissionCenterRequestsAccessibilityAndOpensSettings() {
        let backend = MockPermissionBackend()
        backend.promptResult = false
        let controller = PermissionCenterController(backend: backend)
        controller.refresh()
        controller.requestAccessibility()
        #expect(backend.promptCalls == 1)
        #expect(controller.lastMessage?.contains("请求辅助功能授权") == true)
        controller.openSettings(for: .fullDiskAccess)
        #expect(backend.openCalls == [.fullDiskAccess])
        #expect(controller.lastMessage?.contains("完全磁盘访问") == true)
        backend.openResult = false
        controller.openSettings(for: .finderAutomation)
        #expect(controller.lastMessage?.contains("无法打开系统设置") == true)
        controller.openSettings(for: .administrator)
        #expect(backend.openCalls == [.fullDiskAccess, .finderAutomation])
        #expect(controller.lastMessage?.contains("没有独立") == true)
        #expect(SystemPermissionCenterBackend().status(for: .fullDiskAccess) == .unknown)
    }
}
