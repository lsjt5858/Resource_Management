import Foundation

/// F030 · 单个本地 Mac App Store 应用的范围提示。
///
/// 这里只读取可从 Bundle 的 `Contents/Info.plist` 与包内文件系统直接观察到
/// 的字段；MAS 收据仅判断文件是否存在，**不做**代码签名、权限或购买凭证
/// 校验。收据存在性不能证明该条目仍在架、可安装或属于当前用户。
public struct LocalMASApp: Equatable, Sendable, Identifiable {
    public var id: String { bundlePath }
    public let bundlePath: String
    public let bundleID: String
    public let marketingVersion: String
    public let masReceiptPresent: Bool

    public init(
        bundlePath: String,
        bundleID: String,
        marketingVersion: String,
        masReceiptPresent: Bool
    ) {
        self.bundlePath = bundlePath
        self.bundleID = bundleID
        self.marketingVersion = marketingVersion
        self.masReceiptPresent = masReceiptPresent
    }
}

/// 远端 Lookup 记录中本功能保留的字段。响应里的 `trackViewUrl`、
/// `artistUrl`、截图地址等链接字段一律不建模、不保留、不打开。
public struct AppStoreRemoteEntry: Equatable, Sendable {
    public let bundleID: String
    public let version: String
    public let name: String?
    public let seller: String?
    /// 远端记录里的最低 macOS 版本原始字符串；缺省为 nil。仅作版本对照，
    /// 不据此判定可安装（架构、授权、收据等均不在本功能校验范围）。
    public let minimumOSVersion: String?

    public init(
        bundleID: String,
        version: String,
        name: String?,
        seller: String?,
        minimumOSVersion: String?
    ) {
        self.bundleID = bundleID
        self.version = version
        self.name = name
        self.seller = seller
        self.minimumOSVersion = minimumOSVersion
    }
}

/// 最低系统要求的保守对照结论。满足只代表注入的系统版本号不低于远端要求，
/// 不等于可安装；缺字段、版本号不可解析或本机版本不可得时归为未知，不猜。
public enum AppStoreOSRequirement: Equatable, Sendable {
    /// 有证据：注入的系统版本不低于远端最低要求。
    case met
    /// 有证据：注入的系统版本低于远端最低要求。
    case notMet
    /// 远端缺字段、字段/版本不可解析，或本机版本不可得：不推断满足与否。
    case unknown

    public var title: String {
        switch self {
        case .met: "满足"
        case .notMet: "不满足"
        case .unknown: "未知"
        }
    }
}

/// 保守归类的不可用原因。缺失、格式不兼容、无匹配、网络失败与超时都归入
/// 不可用；任何无法核实的情况都不推断成“已是最新”。
public enum AppStoreUpdateUnavailable: Equatable, Error, Sendable {
    case noSelection
    case invalidBundle
    case missingBundleID
    case missingVersion
    case networkFailure
    case timeout
    case responseTooLarge
    case invalidResponse
    /// 返回记录与所选 Bundle ID 不一致（可能查询期间切换了应用，或返回过期）。
    case bundleIDMismatch
    case nonMacSoftware
    case noMatch
    case unsupportedVersion

    public var title: String {
        switch self {
        case .noSelection: "尚未选择本机 App"
        case .invalidBundle: "所选条目不是可读的 .app 包"
        case .missingBundleID: "包内缺少 Bundle ID"
        case .missingVersion: "包内缺少营销版本号"
        case .networkFailure: "网络请求失败"
        case .timeout: "查询超时"
        case .responseTooLarge: "返回结果超过大小上限"
        case .invalidResponse: "返回内容无法识别"
        case .bundleIDMismatch: "返回条目与所选 Bundle ID 不一致"
        case .nonMacSoftware: "返回条目不是 Mac 软件"
        case .noMatch: "中国区 Store 无此 Bundle ID 的匹配条目"
        case .unsupportedVersion: "版本号格式无法保守比较"
        }
    }
}

/// 单次查询的结论。本机条目与远端记录分开保留，页面据此同时展示两端版本。
public enum AppStoreUpdateOutcome: Equatable, Sendable {
    /// 尚未选择应用（初始态，未发起任何查询）。
    case notSelected
    /// 已在本地选中，尚未发起 Lookup 查询。
    case selectedLocally(LocalMASApp)
    /// 远端有匹配的 Mac 记录，且远端版本不高于本机。
    case upToDate(local: LocalMASApp, remote: AppStoreRemoteEntry, requirement: AppStoreOSRequirement)
    /// 远端版本高于本机。
    case updateAvailable(local: LocalMASApp, remote: AppStoreRemoteEntry, requirement: AppStoreOSRequirement)
    /// 任一保守判定为不可用的路径。
    case unavailable(AppStoreUpdateUnavailable)
}

/// 点分数字版本号的保守比较。
///
/// 只接受由 ASCII 数字组件以点分隔的版本（如 `1.8.2`、`2.4.0`）。任一
/// 版本缺失、含非数字组件、空组件、首尾点或构建后缀时返回 `nil`，调用方
/// 据此判为不可用，而不是猜测相等或谁更新。
public enum DotVersion {
    public static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult? {
        guard let left = components(lhs), let right = components(rhs) else { return nil }
        let count = max(left.count, right.count)
        for index in 0..<count {
            let leftValue = index < left.count ? left[index] : 0
            let rightValue = index < right.count ? right[index] : 0
            if leftValue < rightValue { return .orderedAscending }
            if leftValue > rightValue { return .orderedDescending }
        }
        return .orderedSame
    }

    static func components(_ string: String) -> [Int]? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var parts: [Int] = []
        for piece in trimmed.split(separator: ".", omittingEmptySubsequences: false) {
            guard !piece.isEmpty, piece.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return nil }
            guard let value = Int(piece) else { return nil }
            parts.append(value)
        }
        return parts
    }
}
