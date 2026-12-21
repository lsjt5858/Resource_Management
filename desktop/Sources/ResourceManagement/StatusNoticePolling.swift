import ResourceCore
import Foundation
import UserNotifications

/// Only collect while the app is running and the user has opted into a status notice.
@MainActor final class StatusNoticePolling: NSObject, UNUserNotificationCenterDelegate {
    static let shared = StatusNoticePolling()
    let coordinator = StatusNotificationCoordinatorF070()
    private var worker: Task<Void, Never>?
    func startIfNeeded() {
        if SystemStatusNotificationSinkF070.supported { UNUserNotificationCenter.current().delegate = self }
        guard StatusNotificationF070.Kind.allCases.contains(where: coordinator.enabled) else {
            worker?.cancel(); worker = nil; return
        }
        guard worker == nil else { return }
        worker = Task { [weak self] in
            while !Task.isCancelled {
                if let snap = try? await ReadOnlyCLI.locate().status(), !Task.isCancelled { await self?.coordinator.consume(snap) }
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
            }
        }
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list] }
}
