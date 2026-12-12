import Foundation

/// F028 · 启动项与后台服务只读清单（launchd 配置盘点）。
///
/// 读取边界：
/// - 只盘点明确来源目录下的 plist 配置文件；
/// - 不调用 `launchctl`，不启动、停止、卸载或重载任何服务；
/// - 不执行 plist 引用的程序、脚本或帮助工具；
/// - 只提取 `Label`；`Program` / `ProgramArguments` / `EnvironmentVariables`
///   等键不进入模型、不展示、也不被读取后保留；
/// - 「配置存在」不等于「服务在运行」。本清单不查询运行状态，运行结论一律
///   标记为未核验。
public enum StartupDomain: String, CaseIterable, Sendable, Equatable {
    /// 当前用户 `~/Library/LaunchAgents`。
    case userAgent
    /// 本机 `/Library/LaunchAgents`。
    case localAgent
    /// 本机 `/Library/LaunchDaemons`。
    case localDaemon

    public var title: String {
        switch self {
        case .userAgent: "当前用户 · LaunchAgents"
        case .localAgent: "本机 · LaunchAgents"
        case .localDaemon: "本机 · LaunchDaemons"
        }
    }

    /// 生产环境固定来源根目录。测试始终注入临时目录，不读取宿主来源。
    public var defaultRoot: URL {
        switch self {
        case .userAgent:
            return FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        case .localAgent:
            return URL(fileURLWithPath: "/Library/LaunchAgents", isDirectory: true)
        case .localDaemon:
            return URL(fileURLWithPath: "/Library/LaunchDaemons", isDirectory: true)
        }
    }
}

/// 单条配置的静态读取结果。运行状态另由 ``StartupRunningState`` 表达。
public enum StartupItemState: String, Sendable, Equatable {
    /// plist 可解析且 `Label` 已读取；配置存在，运行状态未核验。
    case configPresent
    /// 不是可解析的 launchd plist，或缺少合法 `Label`。
    case malformedPlist
    /// 文件存在但权限不足或读取失败。
    case unreadable

    public var title: String {
        switch self {
        case .configPresent: "配置存在"
        case .malformedPlist: "plist 损坏"
        case .unreadable: "无法读取"
        }
    }
}

/// 运行状态。本清单不查询 `launchctl` 或进程表，因此任何条目都只能是未核验。
public enum StartupRunningState: Sendable, Equatable {
    case unverified

    public var title: String { "运行未核验" }
}

/// 一条 launchd 配置记录。路径用于定位配置文件；不保留被引用程序的参数。
public struct StartupItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let domain: StartupDomain
    public let label: String?
    public let fileName: String
    public let plistPath: String
    public let state: StartupItemState
    public let running: StartupRunningState

    public init(
        id: String,
        domain: StartupDomain,
        label: String?,
        fileName: String,
        plistPath: String,
        state: StartupItemState,
        running: StartupRunningState
    ) {
        self.id = id
        self.domain = domain
        self.label = label
        self.fileName = fileName
        self.plistPath = plistPath
        self.state = state
        self.running = running
    }
}

/// 单个来源目录的读取结论。缺席、权限问题、部分读取、过期都各自显式标注，
/// 不会被合并成「完整的空清单」。
public enum StartupSourceOutcome: Sendable, Equatable {
    /// 目录存在且其中所有条目均已处理。
    case readComplete
    /// 目录不存在。这是一种明确的来源状态，不等于「完整读取后为空」。
    case directoryMissing
    /// 目录存在但不可读，附带原因。
    case unreadable(String)
    /// 目录可读，但有条目被跳过、损坏、不可读或达到条目上限。
    case partiallyRead
    /// 整体预算到期，该来源尚未读取。
    case expired

    public var title: String {
        switch self {
        case .readComplete: "已完整读取"
        case .directoryMissing: "目录不存在"
        case .unreadable(let reason): "不可读：\(reason)"
        case .partiallyRead: "部分读取"
        case .expired: "读取过期"
        }
    }
}

public struct StartupSourceReport: Identifiable, Sendable, Equatable {
    public var id: String { domain.rawValue }
    public let domain: StartupDomain
    public let rootPath: String
    public let outcome: StartupSourceOutcome
    public let itemCount: Int

    public init(
        domain: StartupDomain,
        rootPath: String,
        outcome: StartupSourceOutcome,
        itemCount: Int
    ) {
        self.domain = domain
        self.rootPath = rootPath
        self.outcome = outcome
        self.itemCount = itemCount
    }
}

/// 一次只读盘点的结果。`complete` 仅在所有来源都 `readComplete` 时为真；
/// 缺席、坏 plist、权限问题、部分读取或过期都会让它保持假。
public struct StartupInventory: Sendable, Equatable {
    public let items: [StartupItem]
    public let sources: [StartupSourceReport]
    public let complete: Bool
    public let readAt: Date

    public init(items: [StartupItem], sources: [StartupSourceReport], complete: Bool, readAt: Date) {
        self.items = items
        self.sources = sources
        self.complete = complete
        self.readAt = readAt
    }

    /// 不属于「完整读取」的来源说明，供页面如实展示限制。
    public var sourceIssues: [StartupSourceReport] {
        sources.filter { $0.outcome != .readComplete }
    }

    public func items(in domain: StartupDomain) -> [StartupItem] {
        items.filter { $0.domain == domain }
    }
}
