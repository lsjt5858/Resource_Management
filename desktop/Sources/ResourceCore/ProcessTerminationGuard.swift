import Foundation

/// F053 · 进程停止/强退的身份与受保护服务守卫模型。
///
/// 只做操作前判断，不发送任何信号、不退出任何进程：
/// - 只有观察到的进程身份（PID、启动时间、可执行路径）与当前完全一致时才允许操作；
/// - 进程已消失、PID 被复用、启动时间或可执行路径变化都视为身份变化并阻止；
/// - 受保护的系统服务与系统可执行路径始终阻止；
/// - 强制退出在允许时附带「可能丢失未保存工作」的提示。
public enum ProcessTerminationGuard {
    public enum Request: Equatable, Sendable {
        case terminate
        case forceQuit

        public var title: String {
            switch self {
            case .terminate: return "请求停止"
            case .forceQuit: return "强制退出"
            }
        }
    }

    public struct ProcessIdentity: Equatable, Sendable {
        public let pid: Int32
        /// 进程启动时间标识（例如内核报告的启动 ticks / 启动秒）；用于检测 PID 复用。
        public let startToken: UInt64
        public let executablePath: String

        public init(pid: Int32, startToken: UInt64, executablePath: String) {
            self.pid = pid
            self.startToken = startToken
            self.executablePath = executablePath
        }
    }

    public enum BlockReason: Equatable, Sendable {
        case invalidIdentity
        case processMissing
        case protectedSystemService(String)
        case identityChanged

        public var message: String {
            switch self {
            case .invalidIdentity:
                return "进程身份信息无效，不能停止。"
            case .processMissing:
                return "进程已不存在，无需停止。"
            case .protectedSystemService(let name):
                return "受保护的系统服务（\(name)）不允许由本工具停止。"
            case .identityChanged:
                return "进程身份已变化（PID、启动时间或可执行路径不一致），已阻止操作。"
            }
        }
    }

    public struct Assessment: Equatable, Sendable {
        public let allowed: Bool
        public let reasons: [BlockReason]
        public let warning: String?

        public init(allowed: Bool, reasons: [BlockReason], warning: String?) {
            self.allowed = allowed
            self.reasons = reasons
            self.warning = warning
        }
    }

    public static let forceQuitWarning = "强制退出可能丢失未保存的工作。"
    public static let protectedNameSet: Set<String> = [
        "launchd", "kernel_task", "WindowServer", "loginwindow", "Finder",
        "mds", "mds_stores", "mdworker", "securityd", "tccd", "notifyd", "configd",
        "powerd", "watchdogd", "airportd", "bluetoothd", "coreaudiod", "runningboardd"
    ]
    public static let protectedPathPrefixes: [String] = [
        "/System/", "/Library/Apple/", "/usr/libexec/", "/usr/sbin/", "/sbin/"
    ]

    public static func assess(
        observed: ProcessIdentity,
        current: ProcessIdentity?,
        request: Request
    ) -> Assessment {
        if observed.pid <= 0 || observed.startToken == 0 || !isValidAbsolutePath(observed.executablePath) {
            return Assessment(allowed: false, reasons: [.invalidIdentity], warning: nil)
        }
        if let protectedName = protectedServiceName(path: observed.executablePath) {
            return Assessment(
                allowed: false,
                reasons: [.protectedSystemService(protectedName)],
                warning: nil
            )
        }
        guard let current else {
            return Assessment(allowed: false, reasons: [.processMissing], warning: nil)
        }
        if current.pid <= 0 || current.startToken == 0 || !isValidAbsolutePath(current.executablePath) {
            return Assessment(allowed: false, reasons: [.invalidIdentity], warning: nil)
        }
        if let protectedName = protectedServiceName(path: current.executablePath) {
            return Assessment(
                allowed: false,
                reasons: [.protectedSystemService(protectedName)],
                warning: nil
            )
        }
        guard observed.pid == current.pid,
              observed.startToken == current.startToken,
              observed.executablePath == current.executablePath else {
            return Assessment(allowed: false, reasons: [.identityChanged], warning: nil)
        }
        let warning: String? = request == .forceQuit ? forceQuitWarning : nil
        return Assessment(allowed: true, reasons: [], warning: warning)
    }

    public static func isProtectedExecutable(path: String) -> Bool {
        protectedServiceName(path: path) != nil
    }

    static func protectedServiceName(path: String) -> String? {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        let name = URL(fileURLWithPath: path).lastPathComponent
        if protectedNameSet.contains(name) { return name }
        if protectedPathPrefixes.contains(where: { path.hasPrefix($0) }) { return name }
        return nil
    }

    private static func isValidAbsolutePath(_ path: String) -> Bool {
        guard path.hasPrefix("/"), path.count > 1, !path.utf8.contains(0) else { return false }
        return !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == "." || $0 == ".." })
    }
}
