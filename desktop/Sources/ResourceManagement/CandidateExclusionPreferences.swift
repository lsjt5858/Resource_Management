import Combine
import Foundation
import ResourceCore

/// One instance is shared by all the app's windows.
@MainActor
final class CandidateExclusionPreferences: ObservableObject {
    private static let key = "cleanupCandidateExclusions"
    private let defaults: UserDefaults

    @Published private(set) var rules: CandidateExclusions?
    private(set) var revision = UUID()

    enum SaveError: LocalizedError {
        case unavailable, failed

        var errorDescription: String? {
            switch self {
            case .unavailable: "无法读取已保存的排除规则，原数据已保留。可在清理页选择「重试读取规则」。"
            case .failed: "未能保存排除规则，本次更改未应用。请重试。"
            }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        rules = Self.load(from: defaults)
    }

    func reloadRules() -> CandidateExclusions? {
        let stored = Self.load(from: defaults)
        publish(stored)
        return stored
    }

    func update(_ edit: (inout CandidateExclusions) throws -> Void) throws {
        guard let current = reloadRules() else { throw SaveError.unavailable }
        var next = current
        try edit(&next)
        guard next != current else { return }
        guard let data = try? JSONEncoder().encode(next) else { throw SaveError.failed }
        defaults.set(data, forKey: Self.key)
        guard defaults.data(forKey: Self.key) == data else {
            if reloadRules() == nil { throw SaveError.unavailable }
            throw SaveError.failed
        }
        publish(next)
    }

    private func publish(_ next: CandidateExclusions?) {
        guard rules != next else { return }
        // @Published delivers the new rules during willSet, so observers need the new revision first.
        revision = UUID()
        rules = next
    }

    private static func load(from defaults: UserDefaults) -> CandidateExclusions? {
        guard let value = defaults.object(forKey: key) else { return CandidateExclusions() }
        guard let data = value as? Data else { return nil }
        return try? JSONDecoder().decode(CandidateExclusions.self, from: data)
    }
}
