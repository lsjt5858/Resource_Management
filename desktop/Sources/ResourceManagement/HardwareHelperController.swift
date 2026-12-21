import Combine
import Foundation
import ResourceCore

@MainActor
protocol HardwareHelperBackend: AnyObject {
    func fanAvailability() -> FanControlState.Availability
    func currentTemperature() -> Double?
    func setFanMode(_ mode: FanControlState.Mode) -> FanControlState.Availability?
    func batteryAvailability() -> BatteryChargeLimitState.Availability
    func setBatteryMode(_ mode: BatteryChargeLimitState.Mode, limitPercent: Int) -> BatteryChargeLimitState.Availability?
}

@MainActor
final class ProcessHardwareHelperBackend: HardwareHelperBackend {
    typealias Runner = (_ executable: String, _ arguments: [String]) -> (status: Int32, stdout: String, stderr: String)?

    private let helperPath: String
    private let runner: Runner
    private let fileManager = FileManager.default

    init(
        helperPath: URL? = nil,
        runner: @escaping Runner = ProcessHardwareHelperBackend.defaultRunner
    ) {
        if let helperPath {
            self.helperPath = helperPath.path
        } else {
            self.helperPath = ProcessHardwareHelperBackend.defaultHelperPath()
        }
        self.runner = runner
    }

    func fanAvailability() -> FanControlState.Availability {
        guard isHelperAvailable else { return .helperNotInstalled }
        guard let result = runner(helperPath, ["fan-availability"]), result.status == 0 else {
            return .insufficientControl
        }
        return parseFanAvailability(result.stdout)
    }

    func currentTemperature() -> Double? {
        guard isHelperAvailable,
              let result = runner(helperPath, ["fan-temperature"]),
              result.status == 0 else { return nil }
        return Double(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func setFanMode(_ mode: FanControlState.Mode) -> FanControlState.Availability? {
        guard isHelperAvailable else { return .helperNotInstalled }
        guard let result = runner(helperPath, ["fan-set", mode.rawValue]), result.status == 0 else {
            return .insufficientControl
        }
        return nil
    }

    func batteryAvailability() -> BatteryChargeLimitState.Availability {
        guard isHelperAvailable else { return .helperNotInstalled }
        guard let result = runner(helperPath, ["battery-availability"]), result.status == 0 else {
            return .insufficientControl
        }
        return parseBatteryAvailability(result.stdout)
    }

    func setBatteryMode(
        _ mode: BatteryChargeLimitState.Mode,
        limitPercent: Int
    ) -> BatteryChargeLimitState.Availability? {
        guard isHelperAvailable else { return .helperNotInstalled }
        guard let result = runner(helperPath, ["battery-set", mode.rawValue, String(limitPercent)]),
              result.status == 0 else {
            return .insufficientControl
        }
        return nil
    }

    private var isHelperAvailable: Bool {
        fileManager.isExecutableFile(atPath: helperPath)
    }

    private func parseFanAvailability(_ output: String) -> FanControlState.Availability {
        switch output.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "available": return .available
        case "noFan": return .noFan
        case "unsupportedHardware": return .unsupportedHardware
        case "helperNotInstalled": return .helperNotInstalled
        default: return .insufficientControl
        }
    }

    private func parseBatteryAvailability(_ output: String) -> BatteryChargeLimitState.Availability {
        switch output.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "available": return .available
        case "noBattery": return .noBattery
        case "unsupportedHardware": return .unsupportedHardware
        case "helperNotInstalled": return .helperNotInstalled
        default: return .insufficientControl
        }
    }

    nonisolated private static func defaultHelperPath() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            "/usr/local/libexec/mole-hardware-helper",
            home.appendingPathComponent("Library/Application Support/ResourceManagement/Helper/mole-hardware-helper").path
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? candidates[0]
    }

    nonisolated private static func defaultRunner(_ executable: String, _ arguments: [String]) -> (status: Int32, stdout: String, stderr: String)? {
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

/// F067 · 风扇调速与回交系统真实控制器。
/// 通过固定硬件助手协议读取可用性与温度、设置自动/降温/强冷档位；未安装助手或硬件不支持时拒绝非自动档。
@MainActor
final class FanControlController: ObservableObject {
    static let shared = FanControlController()

    @Published private(set) var state = FanControlState.State(availability: .helperNotInstalled)
    @Published private(set) var lastMessage: String?

    private let backend: HardwareHelperBackend

    init(backend: HardwareHelperBackend = ProcessHardwareHelperBackend()) {
        self.backend = backend
    }

    func refresh() {
        let availability = backend.fanAvailability()
        state = FanControlState.State(
            availability: availability,
            autoRestoreOnCoolDown: true,
            coolDownThresholdCelsius: 60
        )
        if availability.isAvailable, let temperature = backend.currentTemperature(), temperature <= 60 {
            _ = state.sampleTemperature(temperature)
        }
        lastMessage = availability.isAvailable ? nil : availability.message
    }

    @discardableResult
    func setMode(_ mode: FanControlState.Mode) -> FanControlState.RequestOutcome {
        if mode == .systemAuto {
            guard state.mode != .systemAuto else { return .unchanged }
            if let rejection = backend.setFanMode(.systemAuto) {
                lastMessage = rejection.message
                return .rejected(rejection)
            }
            let outcome = state.requestMode(.systemAuto)
            lastMessage = "已交回系统自动散热。"
            return outcome
        }
        guard state.availability.isAvailable else {
            let outcome = state.requestMode(mode)
            if case .rejected(let availability) = outcome {
                lastMessage = availability.message
            }
            return outcome
        }
        guard state.mode != mode else { return .unchanged }
        if let rejection = backend.setFanMode(mode) {
            lastMessage = rejection.message
            return .rejected(rejection)
        }
        let outcome = state.requestMode(mode)
        lastMessage = "已切换风扇档位：\(mode.title)。"
        return outcome
    }

    @discardableResult
    func sampleTemperature(_ celsius: Double) -> Bool {
        let restored = state.sampleTemperature(celsius)
        guard restored else { return false }
        _ = backend.setFanMode(.systemAuto)
        lastMessage = "温度已回落，自动交回系统散热。"
        return true
    }

    @discardableResult
    func returnToSystem() -> Bool {
        guard state.returnToSystem() else { return false }
        _ = backend.setFanMode(.systemAuto)
        lastMessage = "已交回系统自动散热。"
        return true
    }
}

/// F068 · 电池充电上限与临时充满真实控制器。
/// 通过固定硬件助手协议启用约 80% 充电上限、临时充满后恢复上限或交回系统默认；不适用时拒绝启用。
@MainActor
final class BatteryChargeLimitController: ObservableObject {
    static let shared = BatteryChargeLimitController()

    @Published private(set) var state = BatteryChargeLimitState.State(availability: .helperNotInstalled)
    @Published private(set) var lastMessage: String?

    private let backend: HardwareHelperBackend

    init(backend: HardwareHelperBackend = ProcessHardwareHelperBackend()) {
        self.backend = backend
    }

    func refresh() {
        let availability = backend.batteryAvailability()
        state = BatteryChargeLimitState.State(availability: availability, limitPercent: 80)
        lastMessage = availability.isApplicable ? nil : availability.message
    }

    @discardableResult
    func enableLimit() -> BatteryChargeLimitState.Outcome {
        guard state.isApplicable else {
            let outcome = state.enableLimit()
            if case .rejected(let rejection) = outcome { lastMessage = rejection.message }
            return outcome
        }
        guard !state.isLimiting else { return .unchanged }
        if let rejection = backend.setBatteryMode(.limitEnabled, limitPercent: state.limitPercent) {
            lastMessage = rejection.message
            return .rejected(.availability(rejection))
        }
        let outcome = state.enableLimit()
        if case .applied = outcome { lastMessage = "已启用 \(state.limitPercent)% 充电上限。" }
        return outcome
    }

    @discardableResult
    func startTemporaryFullCharge() -> BatteryChargeLimitState.Outcome {
        guard state.isApplicable, state.mode == .limitEnabled else {
            let outcome = state.startTemporaryFullCharge()
            if case .rejected(let rejection) = outcome { lastMessage = rejection.message }
            return outcome
        }
        if let rejection = backend.setBatteryMode(.temporaryFullCharge, limitPercent: state.limitPercent) {
            lastMessage = rejection.message
            return .rejected(.availability(rejection))
        }
        let outcome = state.startTemporaryFullCharge()
        lastMessage = "已开始临时充满，充满完成后恢复充电上限。"
        return outcome
    }

    @discardableResult
    func completeTemporaryFullCharge() -> BatteryChargeLimitState.Outcome {
        guard state.mode == .temporaryFullCharge else { return .unchanged }
        if let rejection = backend.setBatteryMode(.limitEnabled, limitPercent: state.limitPercent) {
            lastMessage = rejection.message
            return .rejected(.availability(rejection))
        }
        let outcome = state.completeTemporaryFullCharge()
        lastMessage = "临时充满完成，已恢复充电上限。"
        return outcome
    }

    @discardableResult
    func restoreSystemDefault() -> Bool {
        guard state.mode != .systemDefault else { return false }
        if let rejection = backend.setBatteryMode(.systemDefault, limitPercent: state.limitPercent) {
            lastMessage = rejection.message
            return false
        }
        let changed = state.restoreSystemDefault()
        if changed { lastMessage = "已恢复系统默认充电策略。" }
        return changed
    }
}
