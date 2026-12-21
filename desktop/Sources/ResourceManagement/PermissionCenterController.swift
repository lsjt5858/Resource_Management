import AppKit
import ApplicationServices
import Carbon
import Combine
import Foundation

enum PermissionState: String, Equatable, Sendable {
    case granted
    case denied
    case notDetermined
    case unknown

    var label: String {
        switch self {
        case .granted: return "已授予"
        case .denied: return "未授予"
        case .notDetermined: return "未确认"
        case .unknown: return "未核验"
        }
    }
}

@MainActor
protocol PermissionCenterBackend: AnyObject {
    func status(for scope: PermissionScopeF074) -> PermissionState
    func requestAccessibilityPrompt() -> Bool
    func openSystemSettings(for scope: PermissionScopeF074) -> Bool
}

@MainActor
final class SystemPermissionCenterBackend: PermissionCenterBackend {
    func status(for scope: PermissionScopeF074) -> PermissionState {
        switch scope {
        case .accessibility:
            return AXIsProcessTrusted() ? .granted : .denied
        case .fullDiskAccess:
            // No public authoritative per-app FDA query; file readability is not a grant.
            return .unknown
        case .finderAutomation:
            return finderAutomationState()
        case .appManagement, .administrator:
            return .unknown
        }
    }

    func requestAccessibilityPrompt() -> Bool {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    func openSystemSettings(for scope: PermissionScopeF074) -> Bool {
        let anchor: String
        switch scope {
        case .accessibility: anchor = "Privacy_Accessibility"
        case .fullDiskAccess: anchor = "Privacy_AllFiles"
        case .finderAutomation: anchor = "Privacy_Automation"
        case .appManagement: anchor = "Privacy_AppManagement"
        case .administrator: return false
        }
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else { return false }
        return NSWorkspace.shared.open(url)
    }

    private func finderAutomationState() -> PermissionState {
        var target = AEAddressDesc()
        let bundleID = Array("com.apple.finder".utf8)
        let created = bundleID.withUnsafeBufferPointer { pointer in
            AECreateDesc(typeApplicationBundleID, pointer.baseAddress, pointer.count, &target)
        }
        guard created == noErr else { return .unknown }
        defer { AEDisposeDesc(&target) }
        let status = AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, false)
        switch status {
        case OSStatus(noErr): return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(errAEEventWouldRequireUserConsent): return .notDetermined
        default: return .unknown
        }
    }
}

/// F184 · 五类系统权限的分项状态与授权引导。
///
/// 辅助功能、完全磁盘访问与 Finder 自动化使用只读查询；App 管理与管理员权限
/// 由系统按操作授权，不提供公开的全局状态，保持「未核验」并给出系统设置入口。
@MainActor
final class PermissionCenterController: ObservableObject {
    static let shared = PermissionCenterController()

    @Published private(set) var states: [String: PermissionState] = [:]
    @Published private(set) var lastMessage: String?

    private let backend: PermissionCenterBackend

    init(backend: PermissionCenterBackend = SystemPermissionCenterBackend()) {
        self.backend = backend
    }

    func refresh() {
        var next: [String: PermissionState] = [:]
        for scope in PermissionScopeF074.allCases {
            next[scope.rawValue] = backend.status(for: scope)
        }
        states = next
        lastMessage = nil
    }

    func state(for scope: PermissionScopeF074) -> PermissionState {
        states[scope.rawValue] ?? .unknown
    }

    func requestAccessibility() {
        let granted = backend.requestAccessibilityPrompt()
        refresh()
        lastMessage = granted ? "辅助功能已获信任。" : "已请求辅助功能授权，请在系统设置中确认。"
    }

    func openSettings(for scope: PermissionScopeF074) {
        guard scope != .administrator else {
            lastMessage = "管理员授权按操作触发，没有独立的系统设置开关。"; return
        }
        guard backend.openSystemSettings(for: scope) else {
            lastMessage = "无法打开系统设置，请手动进入隐私与安全性。"
            return
        }
        lastMessage = "已打开系统设置：\(scope.title)。"
    }
}
