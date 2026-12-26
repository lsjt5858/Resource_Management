import Foundation

/// 查表传输边界。生产实现只访问 Apple 官方固定 HTTPS 域名；测试用桩返回
/// fixture 数据，不发起真实网络请求、不发送本机信息。
public protocol AppStoreLookupTransport: Sendable {
    func lookup(bundleID: String, country: String) async throws -> Data
}

public enum AppStoreLookupError: Error, Equatable, Sendable {
    case timeout
    case tooLarge
    case invalidResponse
    case transportFailed
}

/// 一次 Lookup 请求的只读摘要，用于页面向用户展示目的地、发送字段与地区。
/// 字段固定：`bundleId`、`country`、`entity=macSoftware`；除此之外不
/// 附带本机标识、Cookie 或个性化参数。
public struct AppStoreLookupRequest: Equatable, Sendable {
    public let bundleID: String
    public let country: String

    public init(bundleID: String, country: String) {
        self.bundleID = bundleID
        self.country = country
    }

    public var destination: String {
        "https://\(AppStoreLookupHTTPClient.host)/lookup"
    }

    public var sentFields: [(name: String, value: String)] {
        [
            ("bundleId", bundleID),
            ("country", country),
            ("entity", "macSoftware")
        ]
    }
}

/// 纯解析与核对：输入 Lookup JSON 数据与所选本机条目，输出查询结论。
/// 不接触网络、不读取或保留响应里的任何 URL 字段。
public enum AppStoreLookupReviewer {
    private struct RemoteRecord: Decodable {
        let bundleId: String?
        let kind: String?
        let version: String?
        let trackName: String?
        let sellerName: String?
        let minimumOsVersion: String?

        private enum CodingKeys: String, CodingKey {
            case bundleId, kind, version, trackName, sellerName, minimumOsVersion
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // 其余字段维持既有解码行为；类型不匹配仍按非法响应处理。
            bundleId = try container.decodeIfPresent(String.self, forKey: .bundleId)
            kind = try container.decodeIfPresent(String.self, forKey: .kind)
            version = try container.decodeIfPresent(String.self, forKey: .version)
            trackName = try container.decodeIfPresent(String.self, forKey: .trackName)
            sellerName = try container.decodeIfPresent(String.self, forKey: .sellerName)
            // 仅此字段放宽：JSON 里是数字/对象/数组等错类型时 fail-soft 为 nil，
            // 系统要求归未知，不拖垮整条记录，也不阻断版本更新比较。
            if let text = try? container.decodeIfPresent(String.self, forKey: .minimumOsVersion) {
                minimumOsVersion = text
            } else {
                minimumOsVersion = nil
            }
        }
    }

    private struct Response: Decodable {
        let resultCount: Int?
        let results: [RemoteRecord]?
    }

    public static func evaluate(
        data: Data,
        selected: LocalMASApp,
        currentSystemVersion: String
    ) -> AppStoreUpdateOutcome {
        let response: Response
        do {
            response = try JSONDecoder().decode(Response.self, from: data)
        } catch {
            return .unavailable(.invalidResponse)
        }

        guard let resultCount = response.resultCount, let records = response.results else {
            return .unavailable(.invalidResponse)
        }
        // 计数与条目数不一致视为响应非法，不猜测哪一条有效。
        guard resultCount == records.count else {
            return .unavailable(.invalidResponse)
        }
        guard !records.isEmpty else { return .unavailable(.noMatch) }

        let matches = records.filter { $0.bundleId == selected.bundleID }
        guard matches.count == 1 else {
            return matches.isEmpty
                ? .unavailable(.bundleIDMismatch)
                : .unavailable(.invalidResponse)
        }
        let record = matches[0]
        guard record.kind == "mac-software" else {
            return .unavailable(.nonMacSoftware)
        }
        guard let remoteVersion = record.version?.trimmingCharacters(in: .whitespacesAndNewlines),
              !remoteVersion.isEmpty,
              let comparison = DotVersion.compare(remoteVersion, selected.marketingVersion)
        else { return .unavailable(.unsupportedVersion) }

        let entry = AppStoreRemoteEntry(
            bundleID: selected.bundleID,
            version: remoteVersion,
            name: record.trackName,
            seller: record.sellerName,
            minimumOSVersion: record.minimumOsVersion
        )
        let requirement = Self.requirement(remoteMinimum: record.minimumOsVersion, currentSystemVersion: currentSystemVersion)
        switch comparison {
        case .orderedDescending:
            return .updateAvailable(local: selected, remote: entry, requirement: requirement)
        case .orderedSame, .orderedAscending:
            return .upToDate(local: selected, remote: entry, requirement: requirement)
        }
    }

    /// 保守对照远端最低系统版本与注入的本机系统版本。任一端不可解析或缺字段
    /// 都归未知；只有两端都是合法点分版本时才判满足/不满足。
    public static func requirement(remoteMinimum: String?, currentSystemVersion: String) -> AppStoreOSRequirement {
        guard let rawMinimum = remoteMinimum?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawMinimum.isEmpty,
              DotVersion.components(rawMinimum) != nil,
              DotVersion.components(currentSystemVersion) != nil,
              let comparison = DotVersion.compare(currentSystemVersion, rawMinimum)
        else { return .unknown }
        switch comparison {
        case .orderedAscending: return .notMet
        case .orderedSame, .orderedDescending: return .met
        }
    }
}

/// 把传输错误映射为保守的不可用结论；解析仍交给 ``AppStoreLookupReviewer``。
public enum AppStoreUpdateChecker {
    /// 当前进程系统版本，格式化为点分字符串；测试可注入任意值替代。
    public static var currentSystemVersionString: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    public static func check(
        local: LocalMASApp,
        transport: AppStoreLookupTransport,
        country: String = AppStoreLookupHTTPClient.defaultCountry,
        currentSystemVersion: String = AppStoreUpdateChecker.currentSystemVersionString
    ) async -> AppStoreUpdateOutcome {
        let data: Data
        do {
            data = try await transport.lookup(bundleID: local.bundleID, country: country)
        } catch AppStoreLookupError.timeout {
            return .unavailable(.timeout)
        } catch AppStoreLookupError.tooLarge {
            return .unavailable(.responseTooLarge)
        } catch {
            return .unavailable(.networkFailure)
        }
        return AppStoreLookupReviewer.evaluate(
            data: data, selected: local, currentSystemVersion: currentSystemVersion)
    }
}

/// 默认 HTTPS 传输：仅请求 Apple 官方固定域名 `itunes.apple.com`。
///
/// - 只允许构造出的 HTTPS 请求；所有重定向一律拒绝；
/// - 不携带 Cookie、不写缓存；先预检查 `Content-Length`，再按字节流式限量；
/// - 有请求级与资源级超时；不读取返回里的任何链接，不下载、不升级。
public final class AppStoreLookupHTTPClient: NSObject, AppStoreLookupTransport, @unchecked Sendable {
    public static let host = "itunes.apple.com"
    public static let defaultCountry = "cn"

    private let session: URLSession
    private let timeout: TimeInterval
    private let responseCap: Int

    public init(timeout: TimeInterval = 8.0, responseCap: Int = 256 * 1024) {
        self.timeout = timeout
        self.responseCap = responseCap
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.httpAdditionalHeaders = ["Accept": "application/json"]
        self.session = URLSession(configuration: configuration)
    }

    public static func makeRequest(bundleID: String, country: String) throws -> URLRequest {
        guard !bundleID.isEmpty, !country.isEmpty else {
            throw AppStoreLookupError.transportFailed
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = "/lookup"
        components.queryItems = [
            URLQueryItem(name: "bundleId", value: bundleID),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "entity", value: "macSoftware")
        ]
        guard let url = components.url, url.scheme == "https", url.host == host else {
            throw AppStoreLookupError.transportFailed
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        return request
    }

    public func lookup(bundleID: String, country: String) async throws -> Data {
        try await fetch(bundleID: bundleID, country: country).data
    }

    /// 内部取证入口：返回响应数据与 HTTP 状态码。生产 `lookup` 只保留数据。
    func fetch(bundleID: String, country: String) async throws -> (data: Data, response: HTTPURLResponse) {
        var request = try Self.makeRequest(bundleID: bundleID, country: country)
        request.timeoutInterval = timeout

        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: self)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode)
            else { throw AppStoreLookupError.invalidResponse }
            if let expected = http.value(forHTTPHeaderField: "Content-Length"),
               let length = Int(expected), length > responseCap {
                throw AppStoreLookupError.tooLarge
            }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                guard data.count <= responseCap else { throw AppStoreLookupError.tooLarge }
            }
            return (data, http)
        } catch let error as AppStoreLookupError {
            throw error
        } catch let error as URLError {
            switch error.code {
            case .timedOut: throw AppStoreLookupError.timeout
            default: throw AppStoreLookupError.transportFailed
            }
        } catch {
            throw AppStoreLookupError.transportFailed
        }
    }
}

extension AppStoreLookupHTTPClient: URLSessionTaskDelegate {
    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willSendRequest request: URLRequest,
        redirectResponse: HTTPURLResponse?,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // 拒绝所有重定向，不跟随到任何其他主机或协议。
        completionHandler(nil)
    }
}
