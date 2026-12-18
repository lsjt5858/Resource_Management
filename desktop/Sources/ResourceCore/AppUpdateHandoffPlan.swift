import Foundation

/// F031 · 应用内升级与外部接力只读计划模型。
///
/// 只生成更新交接建议，不下载、不安装、不打开外部应用或网页：
/// - App Store 与 Homebrew cask 来源固定交由对应渠道处理；
/// - 仅当安装包已通过校验且版本确认较新时，才计划直接安装或交给系统安装器；
/// - 校验或版本条件不满足时，按可用情况交给 App 自带更新器、官方网页或人工处理；
/// - 网页仅接受 https 且包含主机名；不保证每个来源都能一键装完。
public enum AppUpdateHandoffPlanner {
    public enum Source: String, CaseIterable, Equatable, Sendable {
        case appStore
        case homebrewCask
        case vendorUpdater
        case directDownload
        case unknown

        public var title: String {
            switch self {
            case .appStore: return "App Store"
            case .homebrewCask: return "Homebrew cask"
            case .vendorUpdater: return "App 自带更新器"
            case .directDownload: return "直接下载"
            case .unknown: return "未知来源"
            }
        }
    }

    public enum Handoff: Equatable, Sendable {
        case directInstall
        case systemInstaller
        case appStore
        case homebrewBrewUpgrade(token: String?)
        case vendorUpdater
        case vendorWebsite
        case manualReview(String)

        public var title: String {
            switch self {
            case .directInstall: return "直接安装"
            case .systemInstaller: return "交给系统安装器"
            case .appStore: return "打开 App Store"
            case .homebrewBrewUpgrade(let token):
                if let token, !token.isEmpty { return "交给 Homebrew 升级（\(token)）" }
                return "交给 Homebrew 升级"
            case .vendorUpdater: return "打开 App 自带更新器"
            case .vendorWebsite: return "打开官网下载"
            case .manualReview(let reason): return "需人工处理：\(reason)"
            }
        }

        public var requiresManualStep: Bool {
            if case .directInstall = self { return false }
            return true
        }
    }

    public struct Request: Equatable, Sendable {
        public let appName: String
        public let source: Source
        public let caskToken: String?
        public let packageVerified: Bool
        public let isVersionNewer: Bool
        public let isPackageInstaller: Bool
        public let hasVendorUpdater: Bool
        public let officialWebsiteURL: String?

        public init(
            appName: String,
            source: Source,
            caskToken: String? = nil,
            packageVerified: Bool = false,
            isVersionNewer: Bool = false,
            isPackageInstaller: Bool = false,
            hasVendorUpdater: Bool = false,
            officialWebsiteURL: String? = nil
        ) {
            self.appName = appName
            self.source = source
            self.caskToken = caskToken
            self.packageVerified = packageVerified
            self.isVersionNewer = isVersionNewer
            self.isPackageInstaller = isPackageInstaller
            self.hasVendorUpdater = hasVendorUpdater
            self.officialWebsiteURL = officialWebsiteURL
        }
    }

    public struct Plan: Equatable, Sendable {
        public let appName: String
        public let handoff: Handoff
        public let requiresManualStep: Bool
        public let reasons: [String]
        public let warnings: [String]

        public init(
            appName: String,
            handoff: Handoff,
            requiresManualStep: Bool,
            reasons: [String],
            warnings: [String]
        ) {
            self.appName = appName
            self.handoff = handoff
            self.requiresManualStep = requiresManualStep
            self.reasons = reasons
            self.warnings = warnings
        }
    }

    public static let note = "只生成更新交接计划，不下载、不安装、不打开任何外部应用或网页；不保证每个来源都能一键装完。"

    public static func plan(for request: Request) -> Plan {
        let name = request.appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = name.isEmpty ? "未命名应用" : name
        let website = validHTTPSURL(request.officialWebsiteURL)

        switch request.source {
        case .appStore:
            return Plan(
                appName: displayName,
                handoff: .appStore,
                requiresManualStep: true,
                reasons: ["来源为 App Store，交由 App Store 处理更新。"],
                warnings: []
            )
        case .homebrewCask:
            let token = validToken(request.caskToken)
            var warnings: [String] = []
            if token == nil {
                warnings.append("缺少 Homebrew cask token，升级前需确认对应 cask。")
            }
            return Plan(
                appName: displayName,
                handoff: .homebrewBrewUpgrade(token: token),
                requiresManualStep: true,
                reasons: ["来源为 Homebrew cask，交由命令行升级流程处理。"],
                warnings: warnings
            )
        case .unknown:
            var reasons = ["应用来源未知，默认不直接安装更新。"]
            if request.hasVendorUpdater {
                reasons.append("检测到 App 自带更新器，可交由更新器处理。")
                return Plan(
                    appName: displayName,
                    handoff: .vendorUpdater,
                    requiresManualStep: true,
                    reasons: reasons,
                    warnings: []
                )
            }
            if website != nil {
                reasons.append("打开官方网页由用户手动下载。")
                return Plan(
                    appName: displayName,
                    handoff: .vendorWebsite,
                    requiresManualStep: true,
                    reasons: reasons,
                    warnings: []
                )
            }
            return Plan(
                appName: displayName,
                handoff: .manualReview("来源未知且无可用外部更新路径"),
                requiresManualStep: true,
                reasons: reasons,
                warnings: []
            )
        case .vendorUpdater, .directDownload:
            var reasons: [String] = []
            var warnings: [String] = []
            if request.packageVerified {
                reasons.append("安装包已通过校验。")
            } else {
                warnings.append("安装包未通过校验，不直接安装。")
            }
            if request.isVersionNewer {
                reasons.append("可用版本高于已安装版本。")
            } else {
                warnings.append("版本未确认较新，不直接安装。")
            }

            if request.packageVerified && request.isVersionNewer {
                if request.isPackageInstaller {
                    reasons.append("交由系统安装器完成安装。")
                    return Plan(
                        appName: displayName,
                        handoff: .systemInstaller,
                        requiresManualStep: true,
                        reasons: reasons,
                        warnings: warnings
                    )
                }
                reasons.append("条件满足，可直接安装更新包。")
                return Plan(
                    appName: displayName,
                    handoff: .directInstall,
                    requiresManualStep: false,
                    reasons: reasons,
                    warnings: warnings
                )
            }

            if request.hasVendorUpdater {
                reasons.append("检测到 App 自带更新器，交由更新器处理。")
                return Plan(
                    appName: displayName,
                    handoff: .vendorUpdater,
                    requiresManualStep: true,
                    reasons: reasons,
                    warnings: warnings
                )
            }
            if website != nil {
                reasons.append("打开官方网页由用户手动下载。")
                return Plan(
                    appName: displayName,
                    handoff: .vendorWebsite,
                    requiresManualStep: true,
                    reasons: reasons,
                    warnings: warnings
                )
            }
            return Plan(
                appName: displayName,
                handoff: .manualReview("安装包校验或版本条件未满足，且无外部接力路径"),
                requiresManualStep: true,
                reasons: reasons,
                warnings: warnings
            )
        }
    }

    private static func validToken(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.utf8.contains(0) else { return nil }
        return trimmed
    }

    static func validHTTPSURL(_ raw: String?) -> URL? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              !trimmed.contains(where: \.isWhitespace),
              let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let host = components.host,
              !host.isEmpty else { return nil }
        return components.url
    }
}
