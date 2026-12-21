import AppKit
import Combine
import Foundation

enum SelfUpdateChannel: String, CaseIterable, Identifiable, Equatable, Sendable {
    case stable
    case beta

    var id: String { rawValue }
    var title: String { self == .stable ? "稳定版" : "测试版" }
}

struct SelfUpdateRelease: Equatable, Sendable {
    let version: String
    let tag: String
    let isPrerelease: Bool
    let notes: String
    let url: URL
}

enum SelfUpdateError: Error, Equatable, Sendable {
    case network(String)
    case invalidResponse
}

enum SelfUpdateCheckResult: Equatable, Sendable {
    case upToDate(current: String, latest: String)
    case available(current: String, release: SelfUpdateRelease)
    case failed(String)

    var title: String {
        switch self {
        case .upToDate(let current, let latest):
            return "已是最新版本（当前 \(current)，最新 \(latest)）。"
        case .available(let current, let release):
            return "发现新版本 \(release.version)（当前 \(current)）。"
        case .failed(let reason):
            return "检查更新失败：\(reason)"
        }
    }
}

@MainActor
protocol SelfUpdateBackend: AnyObject {
    func currentVersion() -> String
    func fetchReleases() async -> Result<[SelfUpdateRelease], SelfUpdateError>
    func open(_ url: URL) -> Bool
}

@MainActor
final class GitHubSelfUpdateBackend: SelfUpdateBackend {
    private static let releasesURL = URL(string: "https://api.github.com/repos/lsjt5858/Resource_Management/releases?per_page=100")!

    func currentVersion() -> String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? ""
    }

    func fetchReleases() async -> Result<[SelfUpdateRelease], SelfUpdateError> {
        var request = URLRequest(url: Self.releasesURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return .failure(.invalidResponse)
            }
            guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                return .failure(.invalidResponse)
            }
            let releases: [SelfUpdateRelease] = rows.compactMap { row in
                guard row["draft"] as? Bool == false, let tag = row["tag_name"] as? String,
                      let urlString = row["html_url"] as? String,
                      let url = URL(string: urlString), url.scheme == "https", url.host == "github.com",
                      url.path.hasPrefix("/lsjt5858/Resource_Management/releases/tag/"),
                      let version = Self.desktopVersion(for: tag) else { return nil }
                let normalized = version
                return SelfUpdateRelease(
                    version: normalized,
                    tag: tag,
                    isPrerelease: ((row["prerelease"] as? Bool) ?? false) || normalized.contains("-"),
                    notes: (row["body"] as? String) ?? "",
                    url: url
                )
            }
            return .success(releases)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    func open(_ url: URL) -> Bool {
        NSWorkspace.shared.open(url)
    }

    static func normalizeVersion(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("V") || text.hasPrefix("v") { text.removeFirst() }
        return text
    }

    // This checkout also contains the CLI. Only explicit desktop releases are eligible.
    static func desktopVersion(for tag: String) -> String? {
        guard tag.hasPrefix("desktop-v") else { return nil }
        let value = String(tag.dropFirst("desktop-v".count))
        return parseVersion(value) == nil ? nil : value
    }

    static func parseVersion(_ raw: String) -> [Int]? {
        let normalized = normalizeVersion(raw)
        guard normalized.wholeMatch(of: /[0-9]+(?:\.[0-9]+){0,3}(?:-(?:alpha|beta|rc)(?:\.[0-9]+)?)?/) != nil else { return nil }
        let core = normalized.split(separator: "-", maxSplits: 1).first.map(String.init) ?? normalized
        let parts = core.split(separator: ".")
        guard !parts.isEmpty, parts.count <= 4 else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard let number = Int(part), number >= 0 else { return nil }
            numbers.append(number)
        }
        while numbers.count < 4 { numbers.append(0) }
        let suffix = normalized.split(separator: "-", maxSplits: 1).dropFirst().first?.split(separator: ".")
        let rank = ["alpha": 0, "beta": 1, "rc": 2]
        numbers.append(suffix.flatMap { rank[String($0[0])] } ?? 3)
        if let suffix, suffix.count == 2 {
            guard let n = Int(suffix[1]) else { return nil }; numbers.append(n)
        } else { numbers.append(0) }
        return numbers
    }
}

/// F185 · 自身更新检查、渠道与发布页接力。
///
/// 只检查上游发布记录并打开固定发布页；不自动下载、不自动安装、不修改应用包。
@MainActor
final class SelfUpdateController: ObservableObject {
    static let shared = SelfUpdateController()

    @Published var channel: SelfUpdateChannel {
        didSet {
            guard oldValue != channel else { return }
            result = nil
            latestRelease = nil
            defaults.set(channel.rawValue, forKey: Self.channelKey)
        }
    }
    @Published private(set) var isChecking = false
    @Published private(set) var result: SelfUpdateCheckResult?
    @Published private(set) var latestRelease: SelfUpdateRelease?

    private let backend: SelfUpdateBackend
    private let defaults: UserDefaults
    private static let channelKey = "selfUpdate.channel"

    init(backend: SelfUpdateBackend = GitHubSelfUpdateBackend(), defaults: UserDefaults = .standard) {
        self.backend = backend
        self.defaults = defaults
        self.channel = SelfUpdateChannel(rawValue: defaults.string(forKey: Self.channelKey) ?? "") ?? .stable
    }

    var currentVersion: String { backend.currentVersion() }

    @discardableResult
    func check() async -> SelfUpdateCheckResult {
        guard !isChecking else { return result ?? .failed("正在检查更新。") }
        latestRelease = nil
        result = nil
        let current = currentVersion
        guard GitHubSelfUpdateBackend.parseVersion(current) != nil else {
            let failure = SelfUpdateCheckResult.failed("本地桌面构建缺少可比较的版本号。")
            result = failure; return failure
        }
        isChecking = true
        defer { isChecking = false }
        let fetched = await backend.fetchReleases()
        let outcome: SelfUpdateCheckResult
        switch fetched {
        case .failure(let error):
            let reason: String
            switch error {
            case .network(let message): reason = message
            case .invalidResponse: reason = "上游响应无效。"
            }
            outcome = .failed(reason)
        case .success(let releases):
            let eligible = releases.filter { channel == .beta || !$0.isPrerelease }
            guard let latest = eligible.max(by: { Self.compare($0.version, $1.version) == .orderedAscending }) else {
                outcome = .failed("该渠道尚无可用的桌面发布。")
                latestRelease = nil
                result = outcome
                return outcome
            }
            latestRelease = latest
            if Self.compare(latest.version, current) == .orderedDescending {
                outcome = .available(current: current, release: latest)
            } else {
                outcome = .upToDate(current: current, latest: latest.version)
            }
        }
        result = outcome
        return outcome
    }

    @discardableResult
    func openLatestRelease() -> Bool {
        guard let latestRelease else { return false }
        return backend.open(latestRelease.url)
    }

    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        guard let left = GitHubSelfUpdateBackend.parseVersion(lhs),
              let right = GitHubSelfUpdateBackend.parseVersion(rhs) else {
            return lhs.localizedStandardCompare(rhs)
        }
        for (a, b) in zip(left, right) where a != b {
            return a < b ? .orderedAscending : .orderedDescending
        }
        return .orderedSame
    }
}
