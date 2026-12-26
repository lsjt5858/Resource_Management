import Darwin
import Foundation

/// The desktop catalog is not the CLI catalog: four optional service refreshes and
/// eighteen maintenance families, one of which needs the legacy periodic executable.
public enum OptimizeStep: String, CaseIterable, Identifiable, Sendable {
    case input, spotlight, notifications, clipboard
    case quickLook, thumbnails, memory, quarantine, databases, sharedLists, oldNotifications, spotlightRules
    case savedWindows, agents, preferences, login, overrides, images, commands, openWith, permissions, periodic
    public var id: Self { self }
    public static func plan(hasPeriodic: Bool) -> [Self] { allCases.filter { $0 != .periodic || hasPeriodic } }
    public static var localPlan: [Self] { plan(hasPeriodic: FileManager.default.isExecutableFile(atPath: "/usr/sbin/periodic")) }

    public var group: String {
        switch self {
        case .input, .spotlight, .notifications, .clipboard: "修复小毛病"
        case .quickLook, .thumbnails, .memory: "快速查看与内存"
        case .quarantine, .databases, .sharedLists, .oldNotifications: "系统数据库"
        case .spotlightRules: "Spotlight 搜索"
        default: "系统维护"
        }
    }
    public var title: String {
        switch self {
        case .input: "输入法切换"
        case .spotlight: "Spotlight"
        case .notifications: "通知中心"
        case .clipboard: "通用剪贴板"
        case .quickLook: "重建快速查看缓存"
        case .thumbnails: "刷新文件缩略图"
        case .memory: "释放闲置物理内存"
        case .quarantine: "清空下载隔离记录"
        case .databases: "压缩邮件和信息数据"
        case .sharedLists: "清理损坏的最近使用与边栏列表"
        case .oldNotifications: "清理 30 天前的通知记录"
        case .spotlightRules: "清理已卸载 App 遗留的 Spotlight 规则"
        case .savedWindows: "清理 30 天前的窗口状态"
        case .agents: "清理失效后台服务"
        case .preferences: "修复损坏配置文件"
        case .login: "清理失效登录项"
        case .overrides: "恢复 App 休眠与磁盘镜像校验默认值"
        case .images: "弹出闲置磁盘镜像"
        case .commands: "检查已删除 App 留下的命令行工具"
        case .openWith: "清理打开方式里已删除的 App"
        case .permissions: "修复磁盘读写权限"
        case .periodic: "执行系统例行维护"
        }
    }
    var service: String? {
        switch self {
        case .input: "com.apple.TextInputMenuAgent"
        case .spotlight: "com.apple.Spotlight"
        case .notifications: "com.apple.notificationcenterui.agent"
        case .clipboard: "com.apple.coreservices.useractivityd"
        default: nil
        }
    }
    public var repair: Bool { service != nil }
    var exclusion: String {
        switch self {
        case .quickLook, .thumbnails: "cache_refresh"
        case .savedWindows: "saved_state_cleanup"
        case .preferences: "fix_broken_configs"
        case .quarantine: "quarantine_cleanup"
        case .spotlightRules: "spotlight_orphan_rules_cleanup"
        case .databases: "sqlite_vacuum"
        case .login: "login_items_audit"
        case .agents: "launch_agents_cleanup"
        case .overrides: "legacy_overrides_audit"
        case .sharedLists: "shared_file_list_repair"
        case .oldNotifications: "notification_cleanup"
        case .permissions: "disk_permissions_repair"
        case .periodic: "periodic_maintenance"
        default: rawValue
        }
    }
}

public struct OptimizeObservation: Equatable, Sendable {
    public enum State: Sendable { case ready, done, skipped, review, unavailable, failed }
    public let state: State
    public let reason: String
    public let details: [String]
    public init(_ state: State, _ reason: String, details: [String] = []) {
        self.state = state; self.reason = reason; self.details = details
    }
    static let normal = Self(.skipped, "系统状态正常")
    static func count(_ count: Int, incomplete: Bool, unit: String) -> Self {
        if count > 0 { return Self(.review, "\(count) \(unit)待复核" + (incomplete ? "（部分未核实）" : "")) }
        return incomplete ? Self(.unavailable, "部分内容无法核实") : .normal
    }
}

public enum OptimizeLocalPass {
    public typealias Observation = OptimizeObservation

    /// Both scopes inspect the same fixed data sources. Inspection can never invoke a maintenance command.
    @concurrent public static func inspect(_ step: OptimizeStep) async throws -> Observation {
        try Task.checkCancellation()
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        if let label = step.service {
            let target = "gui/\(getuid())/\(label)"
            let result = try await BoundedReadCommand.run(URL(fileURLWithPath: "/bin/launchctl"), arguments: ["print", target],
                                                          timeout: 2, cap: 256 * 1024)
            guard result.status == 0 else { return Observation(.unavailable, "当前用户会话中无法核实服务") }
            let running = String(decoding: result.stdout, as: UTF8.self).split(separator: "\n")
                .contains { $0.trimmingCharacters(in: .whitespaces) == "state = running" }
            return running ? Observation(.ready, "服务运行中，可刷新") : Observation(.skipped, "服务未运行")
        }
        switch step {
        case .quickLook, .thumbnails:
            return fm.isExecutableFile(atPath: "/usr/bin/qlmanage") ? Observation(.ready, "可由系统刷新") : Observation(.unavailable, "qlmanage 不可用")
        case .memory:
            let r = try await BoundedReadCommand.run(URL(fileURLWithPath: "/usr/bin/memory_pressure"), arguments: [], timeout: 3, cap: 64 * 1024)
            guard r.status == 0, let percent = freePercentage(String(decoding: r.stdout, as: UTF8.self)) else { return Observation(.unavailable, "无法读取内存压力") }
            return percent >= 20 ? Observation(.skipped, "内存压力正常") : Observation(.review, "空闲 \(percent)%；可单独复核释放")
        case .savedWindows:
            let r = SavedWindowStateAudit.local()
            return .count(r.candidates.count, incomplete: !r.incomplete.isEmpty || r.candidates.contains(where: \.isPartial), unit: "个旧窗口状态")
        case .quarantine:
            switch await QuarantineHistoryAudit.local().state {
            case .databaseMissing, .empty: return .normal
            case .entries(let n): return .count(n, incomplete: false, unit: "条隔离记录")
            case .unavailable(let reason): return Observation(.unavailable, reason)
            }
        case .databases:
            let r = DatabaseVacuumAudit.local()
            let partial = !r.incomplete.isEmpty || r.entries.contains { if case .unreadable = $0.state { return true }; return $0.state == .notSQLite }
            if !partial, !r.entries.contains(where: { $0.state == .vacuumCandidate }), r.entries.contains(where: { $0.state == .tooLarge }) {
                return Observation(.skipped, "超出数据库维护大小上限")
            }
            return .count(r.entries.filter { $0.state == .vacuumCandidate }.count, incomplete: partial, unit: "个数据库")
        case .sharedLists:
            let r = SharedFileListAudit.local()
            return .count(r.candidates.count, incomplete: !r.incomplete.isEmpty, unit: "个列表")
        case .oldNotifications:
            switch await NotificationHistoryAudit.local().state {
            case .databaseMissing: return .normal
            case .available(_, let n, _): return .count(n, incomplete: false, unit: "条旧通知")
            case .unavailable(let reason): return Observation(.unavailable, reason)
            }
        case .spotlightRules:
            let r = SpotlightRuleAudit.local()
            return .count(r.candidateRules.count, incomplete: !r.available || r.appScanIncomplete || !r.incomplete.isEmpty, unit: "条搜索规则")
        case .agents, .login:
            // Login here covers current-user LaunchAgents only, not the entire modern BTM database.
            let r = step == .agents ? LaunchdProgramAudit.local() : LaunchdProgramAudit.audit(roots: [.init(domain: .userAgent, url: StartupDomain.userAgent.defaultRoot)])
            let uncertain = r.skippedUnverifiable + r.malformed + r.unreadable > 0 || !r.incomplete.isEmpty
            if step == .login && r.findings.isEmpty {
                return Observation(uncertain ? .unavailable : .skipped, uncertain ? "用户启动代理未全部核实" : "用户启动代理未发现失效项")
            }
            return .count(r.findings.count, incomplete: uncertain, unit: "个程序路径")
        case .preferences:
            let r = BrokenPreferenceAudit.local()
            return .count(r.candidates.count, incomplete: !r.incomplete.isEmpty, unit: "个配置")
        case .overrides:
            let r = LegacyOverridesAudit.local()
            return .count(r.findings.count, incomplete: !r.incomplete.isEmpty, unit: "个非默认设置")
        case .images:
            let r = await MountedDiskImageAudit.local()
            guard r.available else { return Observation(.unavailable, r.reason ?? "无法读取镜像") }
            return .count(r.images.filter(\.isDetachCandidate).count, incomplete: false, unit: "个已挂载镜像（需确认占用）")
        case .commands:
            let r = try AppCommandAudit.local()
            let result = Observation.count(r.findings.count, incomplete: !r.incomplete.isEmpty, unit: "个指向缺失 App 的命令链接")
            return Observation(result.state, result.reason, details: r.findings.map { "\($0.id) → \($0.target)（未找到：\($0.bundle)）" } + r.incomplete.map { "未完整核实：\($0)" })
        case .openWith:
            let r = OpenWithRegistrationAudit.local()
            return .count(r.candidates.count, incomplete: !r.available || r.appScanIncomplete || !r.incomplete.isEmpty, unit: "个打开方式")
        case .permissions:
            let attrs = try fm.attributesOfItem(atPath: home.path)
            guard let owner = attrs[.ownerAccountID] as? NSNumber, let mode = attrs[.posixPermissions] as? NSNumber else {
                return Observation(.unavailable, "无法核实主目录权限")
            }
            let ok = owner.uint32Value == getuid() && mode.uint16Value & 0o700 == 0o700 && fm.isWritableFile(atPath: home.path) && fm.isReadableFile(atPath: home.path)
            return ok ? .normal : Observation(.review, "主目录权限需单独确认")
        case .periodic:
            guard fm.isExecutableFile(atPath: "/usr/sbin/periodic") else { return Observation(.unavailable, "此系统无 periodic") }
            let log = URL(fileURLWithPath: "/var/log/daily.out")
            let date = try log.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            guard let date else { return Observation(.unavailable, "例行维护时间未知") }
            return Date().timeIntervalSince(date) < 7 * 86400 ? .normal : Observation(.review, "已超过 7 天，需单独授权")
        case .input, .spotlight, .notifications, .clipboard: return Observation(.unavailable, "无法核实服务")
        }
    }

    static func freePercentage(_ text: String) -> Int? {
        guard let line = text.split(separator: "\n").last(where: { $0.contains("free percentage:") }),
              let n = Int(line.components(separatedBy: "free percentage:").last?.trimmingCharacters(in: .whitespacesAndNewlines).dropLast() ?? ""),
              line.last == "%", (0...100).contains(n) else { return nil }
        return n
    }
}
