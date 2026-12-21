import Combine
import Foundation

enum MemoryCleanupOutcome: Equatable, Sendable {
    case completed
    case notNeeded(String)
    case skipped(String)
    case failed(String)

    var title: String {
        switch self {
        case .completed: return "已完成"
        case .notNeeded(let reason): return "不需要：\(reason)"
        case .skipped(let reason): return "跳过：\(reason)"
        case .failed(let reason): return "失败：\(reason)"
        }
    }
}

@MainActor
protocol MemoryPressureBackend: AnyObject {
    func freePercentage() -> Int?
    func purge() -> (status: Int32, stderr: String)?
}

/// F146 · 释放闲置物理内存真实控制器。
///
/// - 通过固定 `/usr/bin/memory_pressure` 读取系统内存空闲百分比；
/// - 空闲比例正常（≥ 20%）时跳过，不承诺提高速度；
/// - 内存压力偏低时调用固定 `/usr/bin/purge`；失败给出固定提示（可能需要管理员权限）。
@MainActor
final class MemoryCleanupController: ObservableObject {
    static let shared = MemoryCleanupController()

    static let normalFreePercentageThreshold = 20

    @Published private(set) var lastOutcome: MemoryCleanupOutcome?

    private let backend: MemoryPressureBackend

    init(backend: MemoryPressureBackend = ProcessMemoryPressureBackend()) {
        self.backend = backend
    }

    @discardableResult
    func run() -> MemoryCleanupOutcome {
        let outcome: MemoryCleanupOutcome
        guard let free = backend.freePercentage() else {
            outcome = .failed("无法读取内存压力，未执行释放。")
            lastOutcome = outcome
            return outcome
        }
        if free >= Self.normalFreePercentageThreshold {
            outcome = .notNeeded("内存压力正常（空闲 \(free)%），未执行释放。")
            lastOutcome = outcome
            return outcome
        }
        guard let result = backend.purge() else {
            outcome = .failed("无法启动内存释放命令，请稍后重试。")
            lastOutcome = outcome
            return outcome
        }
        if result.status == 0 {
            outcome = .completed
        } else {
            outcome = .failed("内存压力偏低但无法释放内存（可能需要管理员权限），请稍后重试。")
        }
        lastOutcome = outcome
        return outcome
    }
}

@MainActor
final class ProcessMemoryPressureBackend: MemoryPressureBackend {
    private let memoryPressurePath = "/usr/bin/memory_pressure"
    private let purgePath = "/usr/bin/purge"

    func freePercentage() -> Int? {
        guard let result = run(executable: memoryPressurePath, arguments: []),
              result.status == 0 else { return nil }
        return Self.parseFreePercentage(result.stdout)
    }

    func purge() -> (status: Int32, stderr: String)? {
        guard let result = run(executable: purgePath, arguments: []) else { return nil }
        return (result.status, result.stderr)
    }

    static func parseFreePercentage(_ output: String) -> Int? {
        for line in output.split(separator: "\n").reversed() {
            guard let range = line.range(of: "free percentage:") else { continue }
            let rest = line[range.upperBound...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let digits = rest.prefix { $0.isNumber }
            guard !digits.isEmpty, let value = Int(digits), (0...100).contains(value) else {
                return nil
            }
            return value
        }
        return nil
    }

    private func run(executable: String, arguments: [String]) -> (status: Int32, stdout: String, stderr: String)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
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
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        return (
            process.terminationStatus,
            String(data: outData, encoding: .utf8) ?? "",
            String(data: errData, encoding: .utf8) ?? ""
        )
    }
}
