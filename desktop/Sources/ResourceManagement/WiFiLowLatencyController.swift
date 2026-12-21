import Combine
import Foundation

enum WiFiLowLatencyOutcome: Equatable, Sendable {
    case completed
    case blocked(String)
    case failed(String)

    var title: String {
        switch self {
        case .completed: return "已完成"
        case .blocked(let reason): return "已阻止：\(reason)"
        case .failed(let reason): return "失败：\(reason)"
        }
    }
}

@MainActor
protocol WiFiLowLatencyBackend: AnyObject {
    func currentState() -> Bool?
    func setEnabled(_ enabled: Bool) -> WiFiLowLatencyOutcome
}

@MainActor
final class ProcessWiFiLowLatencyBackend: WiFiLowLatencyBackend {
    typealias Runner = (_ executable: String, _ arguments: [String]) -> (status: Int32, stderr: String)?
    typealias StateReader = () -> Bool?

    private let runner: Runner
    private let stateReader: StateReader

    init(
        runner: @escaping Runner = ProcessWiFiLowLatencyBackend.defaultRunner,
        stateReader: @escaping StateReader = ProcessWiFiLowLatencyBackend.defaultStateReader
    ) {
        self.runner = runner
        self.stateReader = stateReader
    }

    func currentState() -> Bool? {
        stateReader()
    }

    func setEnabled(_ enabled: Bool) -> WiFiLowLatencyOutcome {
        let command = "/sbin/ifconfig awdl0 \(enabled ? "up" : "down")"
        let script = "do shell script \"\(command)\" with administrator privileges"
        guard let result = runner("/usr/bin/osascript", ["-e", script]) else {
            return .failed("无法启动系统命令切换 Wi-Fi 低延迟模式。")
        }
        guard result.status == 0 else {
            return .failed("无法切换 Wi-Fi 低延迟模式，可能已取消管理员授权或系统不支持 awdl0。")
        }
        return .completed
    }

    nonisolated private static func defaultRunner(_ executable: String, _ arguments: [String]) -> (status: Int32, stderr: String)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let errPipe = Pipe()
        process.standardOutput = Pipe()
        process.standardError = errPipe
        do {
            try process.run()
        } catch {
            return nil
        }
        process.waitUntilExit()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        return (process.terminationStatus, String(data: errData, encoding: .utf8) ?? "")
    }

    nonisolated private static func defaultStateReader() -> Bool? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/sbin/ifconfig")
        process.arguments = ["awdl0"]
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        do {
            try process.run()
        } catch {
            return nil
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: data, encoding: .utf8) ?? ""
        return output.contains("<UP")
    }
}

/// F066 · Wi-Fi 低延迟模式真实控制器。
///
/// 通过固定 `/sbin/ifconfig awdl0 down/up` 切换无线直连（AWDL）状态；开启需管理员授权，
/// 可能影响 AirDrop、iPhone 镜像、AirPlay 与接力；关闭后恢复。所有切换前要求确认。
@MainActor
final class WiFiLowLatencyController: ObservableObject {
    static let shared = WiFiLowLatencyController()

    @Published private(set) var isEnabled = false
    @Published private(set) var isKnown = false
    @Published private(set) var lastMessage: String?

    private let backend: WiFiLowLatencyBackend

    init(backend: WiFiLowLatencyBackend = ProcessWiFiLowLatencyBackend()) {
        self.backend = backend
    }

    func refresh() {
        if let state = backend.currentState() {
            isEnabled = state
            isKnown = true
        } else {
            isKnown = false
        }
    }

    @discardableResult
    func setEnabled(_ enabled: Bool, confirmed: Bool) -> WiFiLowLatencyOutcome {
        guard confirmed else {
            let outcome = WiFiLowLatencyOutcome.blocked("尚未确认切换 Wi-Fi 低延迟模式。")
            lastMessage = outcome.title
            return outcome
        }
        let outcome = backend.setEnabled(enabled)
        switch outcome {
        case .completed:
            isEnabled = enabled
            isKnown = true
            lastMessage = enabled ? "已开启 Wi-Fi 低延迟模式，无线直连功能暂时让路。" : "已关闭 Wi-Fi 低延迟模式，无线直连功能恢复。"
        case .blocked(let reason):
            lastMessage = "已阻止：\(reason)"
        case .failed(let reason):
            lastMessage = "失败：\(reason)"
            refresh()
        }
        return outcome
    }
}
