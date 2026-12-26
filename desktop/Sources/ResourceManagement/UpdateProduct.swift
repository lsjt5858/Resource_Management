import Foundation
import ResourceCore

/// Each catalog token, bundle identity and installer host is a deliberate mapping.
enum UpdateProduct: String, Sendable {
    case lens, chrome = "google-chrome", pycharm, quark = "quarkclouddrive"

    init?(bundleID: String) {
        switch bundleID {
        case "com.electron.kontena-lens": self = .lens
        case "com.google.Chrome": self = .chrome
        case "com.jetbrains.pycharm": self = .pycharm
        case "com.quark.clouddrive.desktop": self = .quark
        default: return nil
        }
    }

    struct Review: Sendable {
        let outcome: AppStoreUpdateOutcome
        let download: URL?
    }
    private struct Cask: Decodable {
        struct Variant: Decodable { let url, version: String? }
        let token, version, url: String
        var variations: [String: Variant]?
        struct Dependencies: Decodable { let macos: [String: [String]]? }
        let depends_on: Dependencies?
    }
    static var arm: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }
    static var system: String {
        switch ProcessInfo.processInfo.operatingSystemVersion.majorVersion {
        case 14: "sonoma"
        case 15: "sequoia"
        case 26: "tahoe"
        case 27: "golden_gate"
        default: "unknown"
        }
    }
    func review(_ data: Data, local: LocalMASApp, arm: Bool = Self.arm, system: String = Self.system) throws -> Review {
        let cask = try JSONDecoder().decode(Cask.self, from: data)
        guard UpdateProduct(bundleID: local.bundleID) == self, cask.token == rawValue else { throw AppStoreUpdateUnavailable.bundleIDMismatch }
        let variants = cask.variations ?? [:]
        let variant = variants[(arm ? "arm64_" : "") + system]
        if !arm && variant == nil && variants.keys.contains(where: { !$0.contains("linux") && !$0.hasPrefix("arm64_") }) {
            throw AppStoreUpdateUnavailable.invalidResponse
        }
        let version = (variant?.version ?? cask.version).components(separatedBy: ",")[0]
        let current = self == .lens && local.marketingVersion.hasSuffix("-latest") ? String(local.marketingVersion.dropLast(7)) : local.marketingVersion
        guard let order = DotVersion.compare(version, current) else { throw AppStoreUpdateUnavailable.unsupportedVersion }
        let minimum = cask.depends_on?.macos?[">="]?.first
        let requirement = AppStoreLookupReviewer.requirement(remoteMinimum: minimum, currentSystemVersion: AppStoreUpdateChecker.currentSystemVersionString)
        let remote = AppStoreRemoteEntry(bundleID: local.bundleID, version: self == .lens ? version + "-latest" : version,
                                         name: nil, seller: nil, minimumOSVersion: minimum)
        let outcome: AppStoreUpdateOutcome = order == .orderedDescending
            ? .updateAvailable(local: local, remote: remote, requirement: requirement)
            : .upToDate(local: local, remote: remote, requirement: requirement)
        if self == .pycharm { return Review(outcome: outcome, download: nil) }
        let host: String
        switch self {
        case .lens: host = "api.k8slens.dev"
        case .chrome: host = "dl.google.com"
        case .quark: host = "umcdn.quark.cn"
        case .pycharm: throw AppStoreUpdateUnavailable.invalidResponse
        }
        guard let url = URL(string: variant?.url ?? cask.url), url.scheme == "https", url.host == host,
              url.user == nil, url.password == nil, url.port == nil, url.pathExtension.lowercased() == "dmg" else {
            throw AppStoreUpdateUnavailable.invalidResponse
        }
        return Review(outcome: outcome, download: url)
    }
    func lookup(_ local: LocalMASApp) async throws -> Review {
        try await review(PublicUpdateCatalog.cask(rawValue), local: local)
    }
}

enum PublicUpdateCatalog {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 12
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()
    static func cask(_ token: String) async throws -> Data {
        try await read(URL(string: "https://formulae.brew.sh/api/cask/")!.appendingPathComponent(token + ".json"))
    }
    static func read(_ url: URL) async throws -> Data {
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url,
              http.expectedContentLength <= 262144 else { throw AppStoreUpdateUnavailable.invalidResponse }
        var data = Data()
        for try await byte in bytes { guard data.count < 262144 else { throw AppStoreUpdateUnavailable.responseTooLarge }; data.append(byte) }
        return data
    }
}
