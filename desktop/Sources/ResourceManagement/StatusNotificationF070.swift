import Foundation
import ResourceCore
import UserNotifications

@MainActor protocol StatusNotificationSinkF070 {
    func requestPermission() async -> Bool
    func post(_ notice: StatusNotificationF070) async -> Bool
}

struct StatusNotificationF070: Equatable, Sendable {
    enum Kind: String, CaseIterable, Sendable { case disk, accessories }
    let kind: Kind

    var content: (title: String, body: String) {
        switch kind {
        case .disk: ("启动卷空间不足", "剩余空间低于 10% 且不足 30 GB。打开 Mole 状态页查看。")
        case .accessories: ("蓝牙配件电量低", "已连接配件有电量读数低于 20%。打开 Mole 状态页查看。")
        }
    }
}

@MainActor struct SystemStatusNotificationSinkF070: StatusNotificationSinkF070 {
    // SwiftPM's standalone executable has no application identity. Calling
    // UserNotifications there can abort the process instead of throwing.
    static var supported: Bool { Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil }

    func requestPermission() async -> Bool {
        guard Self.supported else { return false }
        return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) == true
    }

    func post(_ notice: StatusNotificationF070) async -> Bool {
        guard Self.supported else { return false }
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional else { return false }
        let content = UNMutableNotificationContent()
        (content.title, content.body) = notice.content
        do {
            try await center.add(UNNotificationRequest(identifier: "resources.status.\(notice.kind.rawValue)", content: content, trigger: nil))
            return true
        } catch { return false }
    }
}

@MainActor final class StatusNotificationCoordinatorF070 {
    private let defaults: UserDefaults
    private let sink: any StatusNotificationSinkF070
    private var delivered: Set<StatusNotificationF070.Kind> = []
    private var sending: Set<StatusNotificationF070.Kind> = []
    private var revisions: [StatusNotificationF070.Kind: UUID] = [:]
    private var episodes: [StatusNotificationF070.Kind: UUID] = [:]

    init(defaults: UserDefaults = .standard, sink: any StatusNotificationSinkF070 = SystemStatusNotificationSinkF070()) {
        self.defaults = defaults
        self.sink = sink
    }

    static func key(_ kind: StatusNotificationF070.Kind) -> String { "statusNotifications.\(kind.rawValue)" }
    func enabled(_ kind: StatusNotificationF070.Kind) -> Bool { defaults.bool(forKey: Self.key(kind)) }

    @discardableResult
    func setEnabled(_ kind: StatusNotificationF070.Kind, _ enabled: Bool) async -> Bool {
        let token = UUID()
        revisions[kind] = token
        if !enabled {
            defaults.set(false, forKey: Self.key(kind))
            delivered.remove(kind)
            return true
        }
        let allowed = await sink.requestPermission()
        guard revisions[kind] == token else { return false }
        defaults.set(allowed, forKey: Self.key(kind))
        return allowed
    }

    func consume(_ snapshot: Snapshot) async {
        let alerts = SnapshotAlertsF070(snapshot: snapshot)
        for kind in StatusNotificationF070.Kind.allCases {
            let low: Bool? = switch kind {
            case .disk: snapshot.disks.flatMap { disks in
                let roots = disks.filter { $0.mount == "/" }
                guard roots.count == 1, let root = roots.first, root.total > 0, root.used <= root.total else { return nil }
                return alerts.rootRemainingBytes != nil
            }
            case .accessories: snapshot.bluetooth.flatMap { list in
                guard list.allSatisfy({ $0.connected == false || ($0.connected == true && $0.battery != nil) }) || !alerts.accessories.isEmpty else { return nil }
                return !alerts.accessories.isEmpty
            }
            }
            guard let low else { continue } // Unknown samples cannot re-arm a warning.
            guard low else { delivered.remove(kind); episodes[kind] = UUID(); continue }
            guard enabled(kind), !delivered.contains(kind), sending.insert(kind).inserted else { continue }
            let token = revisions[kind]
            let episode = episodes[kind]
            let posted = await sink.post(StatusNotificationF070(kind: kind))
            sending.remove(kind)
            if posted && enabled(kind) && revisions[kind] == token && episodes[kind] == episode { delivered.insert(kind) }
        }
    }
}
