import Foundation

/// F069 · 摄像头与麦克风提醒本地偏好模型。
///
/// 只保存按 App、按设备（摄像头/麦克风）关闭或恢复提醒的偏好：
/// - Bundle ID 需为去空白后的有效标识，拒绝空值、`unknown`、含空白/斜杠/控制字符；
/// - 每个设备独立保存静音 Bundle ID 列表，加载时去重、排序并过滤无效值；
/// - 不监听摄像头或麦克风、不记录音视频，也不表示设备当前正在被使用。
public enum PrivacyAlertPreferences {
    public enum Device: String, CaseIterable, Equatable, Sendable {
        case camera
        case microphone

        public var title: String {
            switch self {
            case .camera: return "摄像头"
            case .microphone: return "麦克风"
            }
        }

        public var storageKey: String { "privacyAlertMuted.\(rawValue)" }
    }

    public struct Preferences: Equatable, Sendable {
        private var muted: [Device: Set<String>]

        public init(muted: [Device: Set<String>] = [:]) {
            self.muted = muted
        }

        public func isMuted(bundleID: String, device: Device) -> Bool {
            guard let normalized = normalize(bundleID) else { return false }
            return muted[device]?.contains(normalized) ?? false
        }

        public func mutedBundleIDs(for device: Device) -> [String] {
            Array(muted[device] ?? []).sorted()
        }

        public var mutedCount: Int {
            muted.values.reduce(0) { $0 + $1.count }
        }

        /// 按 App 关闭本地提醒；无效 Bundle ID 返回 false，重复操作保持幂等。
        @discardableResult
        public mutating func mute(bundleID: String, device: Device) -> Bool {
            guard let normalized = normalize(bundleID) else { return false }
            var set = muted[device] ?? []
            set.insert(normalized)
            muted[device] = set
            return true
        }

        /// 恢复指定 App 的本地提醒；无效 Bundle ID 或未关闭时返回 false。
        @discardableResult
        public mutating func restore(bundleID: String, device: Device) -> Bool {
            guard let normalized = normalize(bundleID),
                  var set = muted[device],
                  set.remove(normalized) != nil else { return false }
            muted[device] = set.isEmpty ? nil : set
            return true
        }

        /// 恢复某设备的全部提醒，或传入 nil 恢复所有设备。
        public mutating func restoreAll(device: Device? = nil) {
            if let device {
                muted[device] = nil
            } else {
                muted = [:]
            }
        }
    }

    public static let note = "仅为本地提醒偏好：按 App 关闭或恢复摄像头/麦克风提醒；不监听设备、不记录音视频，也不代表当前正在使用摄像头或麦克风。"

    public static func normalize(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.lowercased() != "unknown",
              !trimmed.contains(where: \.isWhitespace),
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.utf8.contains(0) else { return nil }
        return trimmed
    }

    public static func load(from defaults: UserDefaults) -> Preferences {
        var muted: [Device: Set<String>] = [:]
        for device in Device.allCases {
            let raw = defaults.stringArray(forKey: device.storageKey) ?? []
            var set: Set<String> = []
            for item in raw {
                if let normalized = normalize(item) { set.insert(normalized) }
            }
            if !set.isEmpty { muted[device] = set }
        }
        return Preferences(muted: muted)
    }

    public static func save(_ preferences: Preferences, to defaults: UserDefaults) {
        for device in Device.allCases {
            let ids = preferences.mutedBundleIDs(for: device)
            if ids.isEmpty {
                defaults.removeObject(forKey: device.storageKey)
            } else {
                defaults.set(ids, forKey: device.storageKey)
            }
        }
    }
}
