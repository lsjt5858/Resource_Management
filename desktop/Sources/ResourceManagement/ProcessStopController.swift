import Combine
import Darwin
import Foundation
import ResourceCore

enum ProcessStopOutcome: Equatable, Sendable {
    case completed
    case blocked(String)
    case failed(String)

    var title: String {
        switch self {
        case .completed: return "已发送停止信号"
        case .blocked(let reason): return "已阻止：\(reason)"
        case .failed(let reason): return "失败：\(reason)"
        }
    }
}

@MainActor
protocol ProcessStopBackend: AnyObject {
    func identity(for pid: Int32) -> ProcessTerminationGuard.ProcessIdentity?
    func sendSignal(pid: Int32, force: Bool) -> Bool
}

/// F053 · 进程停止与强退真实控制器。
///
/// - 观察进程身份（PID、启动时间、可执行路径）后再操作；
/// - 每次操作前重新读取当前身份，由 `ProcessTerminationGuard` 校验身份一致且非受保护系统服务；
/// - 通过校验后真实发送 SIGTERM（请求停止）或 SIGKILL（强制退出）；
/// - 强退前界面必须独立确认并提示可能丢失未保存工作。
@MainActor
final class ProcessStopController: ObservableObject {
    static let shared = ProcessStopController()

    @Published private(set) var outcomes: [Int: ProcessStopOutcome] = [:]
    @Published private(set) var lastMessage: String?

    private let backend: ProcessStopBackend
    private var observed: [Int32: ProcessTerminationGuard.ProcessIdentity] = [:]

    init(backend: ProcessStopBackend = SystemProcessStopBackend()) {
        self.backend = backend
    }

    func observe(pids: [Int]) {
        let live = Set(pids.filter { $0 > 0 && $0 <= Int(Int32.max) })
        // 只保留当前榜单中的进程，避免单例长期累积历史 PID 与结果。
        observed = observed.filter { live.contains(Int($0.key)) }
        outcomes = outcomes.filter { live.contains($0.key) }
        for pid in live {
            let id = Int32(pid)
            guard observed[id] == nil else { continue }
            if let current = backend.identity(for: id) {
                observed[id] = current
            }
        }
    }

    @discardableResult
    func stop(_ request: ProcessTerminationGuard.Request, pid: Int) -> ProcessStopOutcome {
        let id = Int32(pid)
        let current = backend.identity(for: id)
        let observedIdentity = observed[id]
        let assessment = ProcessTerminationGuard.assess(
            observed: observedIdentity ?? ProcessTerminationGuard.ProcessIdentity(
                pid: id, startToken: 0, executablePath: ""
            ),
            current: current,
            request: request
        )
        guard assessment.allowed else {
            let reason = assessment.reasons.map(\.message).joined(separator: " ")
            let outcome = ProcessStopOutcome.blocked(reason.isEmpty ? "进程身份校验未通过。" : reason)
            outcomes[pid] = outcome
            return outcome
        }
        guard backend.sendSignal(pid: id, force: request == .forceQuit) else {
            let outcome = ProcessStopOutcome.failed("无法发送停止信号，请检查进程权限。")
            outcomes[pid] = outcome
            return outcome
        }
        outcomes[pid] = .completed
        observed.removeValue(forKey: id)
        return .completed
    }

    func stopSelected(pids: [Int], request: ProcessTerminationGuard.Request) -> [Int: ProcessStopOutcome] {
        var results: [Int: ProcessStopOutcome] = [:]
        for pid in pids {
            results[pid] = stop(request, pid: pid)
        }
        return results
    }

    func outcome(for pid: Int) -> ProcessStopOutcome? {
        outcomes[pid]
    }

    func reset() {
        outcomes = [:]
        observed = [:]
        lastMessage = nil
    }
}

/// 真实后端：`proc_pidinfo` / `proc_pidpath` 读取身份，`kill(2)` 发送信号。
@MainActor
final class SystemProcessStopBackend: ProcessStopBackend {
    func identity(for pid: Int32) -> ProcessTerminationGuard.ProcessIdentity? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let infoSize = Int32(MemoryLayout<proc_bsdinfo>.size)
        let infoResult = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, infoSize)
        guard infoResult == infoSize else { return nil }
        var buffer = [CChar](repeating: 0, count: 4096)
        let pathLength = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard pathLength > 0 else { return nil }
        let pathBytes = buffer.prefix(Int(pathLength)).prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        let path = String(decoding: pathBytes, as: UTF8.self)
        let startToken = UInt64(info.pbi_start_tvsec) * 1_000_000 + UInt64(info.pbi_start_tvusec)
        return ProcessTerminationGuard.ProcessIdentity(
            pid: pid,
            startToken: startToken,
            executablePath: path
        )
    }

    func sendSignal(pid: Int32, force: Bool) -> Bool {
        kill(pid, force ? SIGKILL : SIGTERM) == 0
    }
}
