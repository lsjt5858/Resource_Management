import AppKit
import Combine
import CoreAudio
import CoreMediaIO
import Foundation
import ResourceCore
import UserNotifications

struct PrivacyActiveApp: Identifiable, Equatable, Sendable {
    let bundleID: String
    let name: String
    let pid: Int32

    var id: String { bundleID }
}

struct PrivacyUsageSnapshot: Equatable, Sendable {
    var microphoneApps: [PrivacyActiveApp] = []
    var cameraInUse: Bool = false
    var cameraKnown: Bool = true
    var microphoneKnown: Bool = true
}

struct PrivacyAlertEvent: Identifiable, Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
        case camera
        case microphone

        var title: String {
            switch self {
            case .camera: return "摄像头"
            case .microphone: return "麦克风"
            }
        }
    }

    let id: UUID
    let kind: Kind
    let appName: String
    let bundleID: String?
    let date: Date

    init(kind: Kind, appName: String, bundleID: String? = nil, date: Date = Date()) {
        self.id = UUID()
        self.kind = kind
        self.appName = appName
        self.bundleID = bundleID
        self.date = date
    }
}

@MainActor
protocol PrivacyUsageDetecting: AnyObject {
    func detect() -> PrivacyUsageSnapshot
}

@MainActor
protocol PrivacyNotificationSink {
    func requestPermission() async -> Bool
    func post(kind: PrivacyAlertEvent.Kind, appName: String) async -> Bool
}

@MainActor
struct SystemPrivacyNotificationSink: PrivacyNotificationSink {
    static var supported: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    func requestPermission() async -> Bool {
        guard Self.supported else { return false }
        return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) == true
    }

    func post(kind: PrivacyAlertEvent.Kind, appName: String) async -> Bool {
        guard Self.supported else { return false }
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional else { return false }
        let content = UNMutableNotificationContent()
        switch kind {
        case .camera:
            content.title = "摄像头正在使用"
            content.body = "检测到摄像头被占用。打开资源管理查看设备状态。"
        case .microphone:
            content.title = "麦克风正在使用"
            content.body = "\(appName) 正在使用麦克风。打开资源管理查看详情。"
        }
        do {
            try await center.add(UNNotificationRequest(
                identifier: "privacy.\(kind.rawValue).\(UUID().uuidString)",
                content: content,
                trigger: nil
            ))
            return true
        } catch {
            return false
        }
    }
}

/// F069 · 摄像头与麦克风提醒真实控制器。
///
/// - 使用 CoreAudio 查询正在输入麦克风的应用（Bundle ID / PID / 名称）；
/// - 使用 CoreMediaIO 查询摄像头设备是否正在被占用；
/// - 设备新进入使用状态时生成应用内本地提醒，可按 App 关闭/恢复麦克风提醒并持久化；
/// - 不录音录像、不访问音视频内容；摄像头无法识别使用应用，只提示设备占用。
@MainActor
final class PrivacyAlertController: ObservableObject {
    static let shared = PrivacyAlertController()

    @Published private(set) var snapshot = PrivacyUsageSnapshot()
    @Published private(set) var preferences: PrivacyAlertPreferences.Preferences
    @Published private(set) var recentAlerts: [PrivacyAlertEvent] = []
    @Published private(set) var isMonitoring = false
    @Published private(set) var systemNotificationsEnabled = false

    @Published private(set) var notificationMessage: String?
    private var permissionRevision = UUID()
    private let detector: PrivacyUsageDetecting
    private let defaults: UserDefaults
    private let pollInterval: TimeInterval
    private let notificationSink: any PrivacyNotificationSink
    private var timer: Timer?
    private var knownMicrophoneIDs: Set<String> = []
    private var cameraWasInUse = false
    private static let notificationsKey = "privacyAlerts.systemNotifications"

    init(
        detector: PrivacyUsageDetecting = SystemPrivacyUsageDetector(),
        defaults: UserDefaults = .standard,
        pollInterval: TimeInterval = 2.0,
        notificationSink: any PrivacyNotificationSink = SystemPrivacyNotificationSink()
    ) {
        self.detector = detector
        self.defaults = defaults
        self.pollInterval = max(0.1, pollInterval)
        self.notificationSink = notificationSink
        self.preferences = PrivacyAlertPreferences.load(from: defaults)
        self.systemNotificationsEnabled = defaults.bool(forKey: Self.notificationsKey)
    }

    @discardableResult
    func setSystemNotificationsEnabled(_ enabled: Bool) async -> Bool {
        let token = UUID(); permissionRevision = token
        notificationMessage = nil
        guard enabled else {
            systemNotificationsEnabled = false
            defaults.set(false, forKey: Self.notificationsKey)
            return true
        }
        let allowed = await notificationSink.requestPermission()
        guard permissionRevision == token else { return false }
        if !allowed { notificationMessage = "未取得通知权限：请从已安装的 .app 运行，并在系统设置 → 通知中允许提醒。" }
        systemNotificationsEnabled = allowed
        defaults.set(allowed, forKey: Self.notificationsKey)
        if allowed { startMonitoring() }
        return allowed
    }

    func resumeNotificationsIfEnabled() { if systemNotificationsEnabled { startMonitoring() } }
    func leaveTool() { if !systemNotificationsEnabled { stopMonitoring() } }

    func startMonitoring() {
        guard !isMonitoring else { return }
        isMonitoring = true
        knownMicrophoneIDs = []
        cameraWasInUse = false
        poll()
        let timer = Timer(timeInterval: pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isMonitoring else { return }
                self.poll()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
        isMonitoring = false
    }

    func poll() {
        let next = detector.detect()
        snapshot = next
        let activeIDs = Set(next.microphoneApps.map(\.bundleID))
        for app in next.microphoneApps where next.microphoneKnown && !knownMicrophoneIDs.contains(app.bundleID) {
            if !preferences.isMuted(bundleID: app.bundleID, device: .microphone) {
                appendAlert(PrivacyAlertEvent(
                    kind: .microphone,
                    appName: app.name,
                    bundleID: app.bundleID
                ))
            }
        }
        if next.microphoneKnown { knownMicrophoneIDs = activeIDs }
        if next.cameraKnown {
            if next.cameraInUse && !cameraWasInUse {
                appendAlert(PrivacyAlertEvent(kind: .camera, appName: "摄像头"))
            }
            cameraWasInUse = next.cameraInUse
        }
    }

    @discardableResult
    func mute(bundleID: String, device: PrivacyAlertPreferences.Device) -> Bool {
        var next = preferences
        guard next.mute(bundleID: bundleID, device: device) else { return false }
        preferences = next
        PrivacyAlertPreferences.save(next, to: defaults)
        return true
    }

    @discardableResult
    func restore(bundleID: String, device: PrivacyAlertPreferences.Device) -> Bool {
        var next = preferences
        guard next.restore(bundleID: bundleID, device: device) else { return false }
        preferences = next
        PrivacyAlertPreferences.save(next, to: defaults)
        return true
    }

    func restoreAll(device: PrivacyAlertPreferences.Device) {
        var next = preferences
        next.restoreAll(device: device)
        preferences = next
        PrivacyAlertPreferences.save(next, to: defaults)
    }

    func isMuted(bundleID: String, device: PrivacyAlertPreferences.Device) -> Bool {
        preferences.isMuted(bundleID: bundleID, device: device)
    }

    func mutedBundleIDs(for device: PrivacyAlertPreferences.Device) -> [String] {
        preferences.mutedBundleIDs(for: device)
    }

    func clearAlerts() {
        recentAlerts.removeAll()
    }

    private func appendAlert(_ alert: PrivacyAlertEvent) {
        recentAlerts.insert(alert, at: 0)
        if recentAlerts.count > 20 {
            recentAlerts = Array(recentAlerts.prefix(20))
        }
        guard systemNotificationsEnabled else { return }
        let sink = notificationSink
        Task {
            guard systemNotificationsEnabled else { return }
            if !(await sink.post(kind: alert.kind, appName: alert.appName)), systemNotificationsEnabled {
                notificationMessage = "系统未接收本次提醒；请检查通知权限。应用内提醒仍保留。"
            }
        }
    }
}

/// 真实检测后端：只读取设备与进程的占用元数据，不读取音视频内容。
@MainActor
final class SystemPrivacyUsageDetector: PrivacyUsageDetecting {
    func detect() -> PrivacyUsageSnapshot {
        let microphone = Self.microphoneUsage()
        let camera = Self.cameraUsage()
        return PrivacyUsageSnapshot(
            microphoneApps: microphone.apps,
            cameraInUse: camera.inUse,
            cameraKnown: camera.known,
            microphoneKnown: microphone.known
        )
    }

    private static func microphoneUsage() -> (apps: [PrivacyActiveApp], known: Bool) {
        var listAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &listAddress, 0, nil, &size) == noErr else {
            return ([], false)
        }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        guard count > 0 else { return ([], true) }
        var objectIDs = [AudioObjectID](repeating: 0, count: count)
        let listStatus = objectIDs.withUnsafeMutableBufferPointer { buffer in
            AudioObjectGetPropertyData(
                system,
                &listAddress,
                0,
                nil,
                &size,
                buffer.baseAddress!
            )
        }
        guard listStatus == noErr else { return ([], false) }

        var apps: [PrivacyActiveApp] = []
        for objectID in objectIDs {
            var runningAddress = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningInput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var running: UInt32 = 0
            var runningSize = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(
                objectID, &runningAddress, 0, nil, &runningSize, &running
            ) == noErr, running != 0 else { continue }

            var pidAddress = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyPID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            _ = AudioObjectGetPropertyData(
                objectID, &pidAddress, 0, nil, &pidSize, &pid
            )

            var bundleAddress = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyBundleID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var bundleID: Unmanaged<CFString>?
            var bundleSize = UInt32(MemoryLayout.size(ofValue: bundleID))
            guard AudioObjectGetPropertyData(
                objectID, &bundleAddress, 0, nil, &bundleSize, &bundleID
            ) == noErr, let bundleID else { continue }
            let rawBundleID = bundleID.takeRetainedValue() as String
            guard let normalized = PrivacyAlertPreferences.normalize(rawBundleID) else { continue }
            let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? normalized
            if !apps.contains(where: { $0.bundleID == normalized }) {
                apps.append(PrivacyActiveApp(bundleID: normalized, name: name, pid: pid))
            }
        }
        return (apps.sorted { $0.bundleID < $1.bundleID }, true)
    }

    private static func cameraUsage() -> (inUse: Bool, known: Bool) {
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var listAddress = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &listAddress, 0, nil, &size) == noErr else {
            return (false, false)
        }
        let count = Int(size) / MemoryLayout<CMIOObjectID>.size
        guard count > 0 else { return (false, true) }
        var devices = [CMIOObjectID](repeating: 0, count: count)
        var usedSize: UInt32 = 0
        let status = devices.withUnsafeMutableBufferPointer { buffer in
            CMIOObjectGetPropertyData(
                system, &listAddress, 0, nil, size, &usedSize, buffer.baseAddress!
            )
        }
        guard status == noErr else { return (false, false) }

        var anyRunning = false
        for device in devices {
            var runningAddress = CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
            )
            var running: UInt32 = 0
            let runningSize = UInt32(MemoryLayout<UInt32>.size)
            var runningUsed: UInt32 = 0
            if CMIOObjectGetPropertyData(
                device, &runningAddress, 0, nil, runningSize, &runningUsed, &running
            ) == noErr, running != 0 {
                anyRunning = true
                break
            }
        }
        return (anyRunning, true)
    }
}
