import CoreFoundation
import Darwin
import Foundation

// MARK: - F143 下载隔离记录只读统计

/// F143 · Gatekeeper 下载隔离记录只读统计。
///
/// 参考上游 `lib/optimize/tasks.sh` 的 `opt_quarantine_cleanup`：
/// - 固定数据库 `~/Library/Preferences/com.apple.LaunchServices.QuarantineEventsV2`；
/// - 仅以 `sqlite3 -readonly` 执行 `SELECT COUNT(*) FROM LSQuarantineEvent;`，
///   只解析数字行数，不读取、不输出 URL 或其他记录内容；
/// - 数据库缺失视为空；符号链接、非普通文件、无读取权限、工具失败、超时、
///   结果非数字或取消都保守标记为不可用，不误报为空；
/// - 不清空记录、不 VACUUM、不修改隔离标记，也不修改数据库文件。
public enum QuarantineHistoryAudit {
    public enum State: Equatable, Sendable {
        case databaseMissing
        case empty
        case entries(Int)
        case unavailable(String)
    }

    public struct Report: Equatable, Sendable {
        public let state: State
        /// 相对 home 的固定数据库路径，不包含宿主绝对路径。
        public let databasePath: String

        public init(state: State, databasePath: String = QuarantineHistoryAudit.databaseRelativePath) {
            self.state = state
            self.databasePath = databasePath
        }
    }

    public static let databaseRelativePath = "Library/Preferences/com.apple.LaunchServices.QuarantineEventsV2"
    public static let note = "只读统计 Gatekeeper 下载隔离记录条数，不读取记录内容、不清空记录，也不改变文件隔离标记。"

    private static let query = "SELECT COUNT(*) FROM LSQuarantineEvent;"
    private static let maxOutputBytes: UInt64 = 64 * 1024

    /// 测试注入的只读命令 runner；生产实现调用 `BoundedReadCommand.run`。
    typealias CommandRunner = @Sendable (
        _ executable: URL,
        _ arguments: [String],
        _ timeout: TimeInterval,
        _ cap: UInt64,
        _ environment: [String]
    ) async throws -> BoundedReadCommand.Result

    /// 生产入口：只读统计当前用户 home 下的隔离记录数据库。
    public static func local(deadlineSeconds: Double = 2) async -> Report {
        await scan(
            root: FileManager.default.homeDirectoryForCurrentUser,
            deadlineSeconds: deadlineSeconds
        ) { executable, arguments, timeout, cap, environment in
            try await BoundedReadCommand.run(
                executable,
                arguments: arguments,
                timeout: timeout,
                cap: cap,
                environment: environment
            )
        }
    }

    /// 测试注入入口：root 与 runner 都由调用方提供，不访问真实 HOME 或数据库。
    static func scan(
        root: URL,
        deadlineSeconds: Double = 2,
        runner: @escaping CommandRunner
    ) async -> Report {
        let rootPath = root.standardizedFileURL.path
        let databasePath = rootPath + "/" + databaseRelativePath
        if Task.isCancelled {
            return Report(state: .unavailable("检查已取消"))
        }

        var pathInfo = stat()
        if lstat(databasePath, &pathInfo) != 0 {
            let code = errno
            if code == ENOENT || code == ENOTDIR {
                return Report(state: .databaseMissing)
            }
            if code == EACCES || code == EPERM {
                return Report(state: .unavailable("数据库路径没有读取权限"))
            }
            return Report(state: .unavailable("无法读取数据库路径信息"))
        }
        guard pathInfo.st_mode & S_IFMT == S_IFREG else {
            return Report(state: .unavailable("数据库路径是符号链接或非普通文件，未跟随"))
        }
        let probeFD = databasePath.withCString {
            Darwin.open($0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        }
        guard probeFD >= 0 else {
            let code = errno
            if code == ENOENT { return Report(state: .databaseMissing) }
            if code == EACCES || code == EPERM {
                return Report(state: .unavailable("数据库没有读取权限"))
            }
            return Report(state: .unavailable("数据库无法读取"))
        }
        close(probeFD)

        let budget = max(deadlineSeconds, 0)
        let deadline = ProcessInfo.processInfo.systemUptime + budget
        guard deadline > ProcessInfo.processInfo.systemUptime else {
            return Report(state: .unavailable("检查时间预算已耗尽"))
        }

        let result: BoundedReadCommand.Result
        do {
            result = try await runner(
                URL(fileURLWithPath: "/usr/bin/sqlite3"),
                ["-readonly", databasePath, query],
                2,
                maxOutputBytes,
                []
            )
        } catch is CancellationError {
            return Report(state: .unavailable("检查已取消"))
        } catch CLIError.timeout {
            return Report(state: .unavailable("检查超时"))
        } catch CLIError.tooLarge {
            return Report(state: .unavailable("返回结果超出上限"))
        } catch {
            return Report(state: .unavailable("sqlite3 或数据库不可用"))
        }

        if Task.isCancelled {
            return Report(state: .unavailable("检查已取消"))
        }
        guard result.status == 0, result.stderr.isEmpty else {
            return Report(state: .unavailable("数据库读取失败"))
        }
        guard let text = String(data: result.stdout, encoding: .utf8) else {
            return Report(state: .unavailable("返回结果无法识别"))
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.allSatisfy({ $0.isASCII && $0.isNumber }),
              let count = Int(trimmed) else {
            return Report(state: .unavailable("返回结果无法识别"))
        }
        return Report(state: count == 0 ? .empty : .entries(count))
    }
}

// MARK: - F149 Spotlight 遗留规则只读检查

/// F149 · 卸载 App 遗留 Spotlight 规则只读检查。
///
/// 参考上游 `lib/optimize/tasks.sh` 的 `opt_prune_spotlight_orphan_rules`：
/// - 只读解析 `~/Library/Preferences/com.apple.Spotlight.plist` 的
///   `EnabledPreferenceRules` 数组，不修改偏好设置、不删除规则；
/// - `System.*`、`com.apple.*`、非反向域名形状以及首段非小写字母/数字的条目
///   （如 `Custom.relatedContents` 等内置开关）一律保留；
/// - 只对形状像应用 Bundle ID 的规则，在固定应用目录中查找 `.app` 包的
///   `CFBundleIdentifier` 证据；未发现证据的列为待确认候选；
/// - 应用目录扫描不完整（时间预算、条目上限或不可读根）时不把未发现当作
///   可清理候选；全程不跟随符号链接，不读取规则以外内容。
public enum SpotlightRuleAudit {
    public struct Report: Equatable, Sendable {
        public let available: Bool
        /// `available == false` 时的简短原因。
        public let reason: String?
        /// 形状像应用、且在固定应用目录中未发现安装证据的规则（保持原顺序）。
        public let candidateRules: [String]
        public let checkedRules: Int
        public let keptRules: Int
        public let appScanIncomplete: Bool
        public let incomplete: [String]

        public init(
            available: Bool,
            reason: String?,
            candidateRules: [String],
            checkedRules: Int,
            keptRules: Int,
            appScanIncomplete: Bool,
            incomplete: [String]
        ) {
            self.available = available
            self.reason = reason
            self.candidateRules = candidateRules
            self.checkedRules = checkedRules
            self.keptRules = keptRules
            self.appScanIncomplete = appScanIncomplete
            self.incomplete = incomplete
        }
    }

    public static let preferenceRelativePath = "Library/Preferences/com.apple.Spotlight.plist"
    public static let note = "只读列出形状像应用、且在固定应用目录中未发现安装证据的 Spotlight 规则供复核；不改写偏好设置、不删除任何规则。"

    private static let maxPlistBytes = 512 * 1024

    /// 生产入口：只读检查当前用户 home 下的 Spotlight 规则。
    public static func local(deadlineSeconds: Double = 3) -> Report {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let appRoots = [
            home.appendingPathComponent("Applications", isDirectory: true),
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/Applications/Utilities", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true)
        ]
        return scan(root: home, appRoots: appRoots, deadlineSeconds: deadlineSeconds)
    }

    /// 测试注入入口：root 与应用目录列表都由调用方提供，不访问真实 HOME 或系统目录。
    static func scan(
        root: URL,
        appRoots: [URL],
        deadlineSeconds: Double = 3,
        entryLimit: Int = 300
    ) -> Report {
        let budget = max(deadlineSeconds, 0)
        let deadline = ProcessInfo.processInfo.systemUptime + budget
        let rootPath = root.standardizedFileURL.path

        let readOutcome = optReadFile(
            rootPath: rootPath,
            relative: preferenceRelativePath,
            maxBytes: maxPlistBytes
        )
        let rules: [String]
        switch readOutcome {
        case .missing:
            return Report(
                available: true,
                reason: nil,
                candidateRules: [],
                checkedRules: 0,
                keptRules: 0,
                appScanIncomplete: false,
                incomplete: []
            )
        case .notRealDirectory:
            return unavailable("偏好设置路径是符号链接或非目录，未跟随")
        case .unreadable:
            return unavailable("无法读取 Spotlight 偏好设置")
        case .tooLarge:
            return unavailable("Spotlight 偏好设置超过读取上限")
        case .data(let data):
            guard let parsed = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
                  let dictionary = parsed as? [String: Any] else {
                return unavailable("Spotlight 偏好设置无法解析")
            }
            guard let rawRules = dictionary["EnabledPreferenceRules"] else {
                return Report(
                    available: true,
                    reason: nil,
                    candidateRules: [],
                    checkedRules: 0,
                    keptRules: 0,
                    appScanIncomplete: false,
                    incomplete: []
                )
            }
            guard let array = rawRules as? [Any] else {
                return unavailable("规则列表格式异常")
            }
            var collected: [String] = []
            for element in array {
                guard let text = element as? String else {
                    return unavailable("规则列表包含非字符串条目")
                }
                collected.append(text)
            }
            rules = collected
        }

        var systemOrBuiltin = 0
        var appShaped: [String] = []
        for rule in rules {
            if rule.hasPrefix("System.") || rule.hasPrefix("com.apple.") || !isAppShapedRule(rule) {
                systemOrBuiltin += 1
            } else {
                appShaped.append(rule)
            }
        }

        var incomplete: [String] = []
        var appScanIncomplete = false
        var installedIDs: Set<String> = []
        if !appShaped.isEmpty {
            let outcome = collectInstalledBundleIDs(
                appRoots: appRoots,
                deadline: deadline,
                budget: budget,
                entryLimit: entryLimit,
                incomplete: &incomplete
            )
            installedIDs = outcome.ids
            appScanIncomplete = outcome.incomplete
        }

        var candidates: [String] = []
        var kept = systemOrBuiltin
        if appShaped.isEmpty {
            // 没有应用形状规则时无需扫描应用目录。
        } else if appScanIncomplete {
            kept += appShaped.count
        } else {
            for rule in appShaped {
                if installedIDs.contains(rule) {
                    kept += 1
                } else {
                    candidates.append(rule)
                }
            }
        }

        return Report(
            available: true,
            reason: nil,
            candidateRules: candidates,
            checkedRules: rules.count,
            keptRules: kept,
            appScanIncomplete: appScanIncomplete,
            incomplete: incomplete
        )
    }

    private static func unavailable(_ reason: String) -> Report {
        Report(
            available: false,
            reason: reason,
            candidateRules: [],
            checkedRules: 0,
            keptRules: 0,
            appScanIncomplete: false,
            incomplete: []
        )
    }

    /// 与上游一致：反向域名形状、每段非空且只含 ASCII 字母数字与 `-`/`_`，
    /// 首段必须全为小写字母或数字；`System.*` 与 `com.apple.*` 在调用前已保留。
    static func isAppShapedRule(_ rule: String) -> Bool {
        let parts = rule.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return false }
        guard let first = parts.first,
              !first.isEmpty,
              first.allSatisfy({ ch in ch.isASCII && (ch.isLowercase || ch.isNumber) }) else {
            return false
        }
        for part in parts {
            guard !part.isEmpty else { return false }
            guard part.allSatisfy({ ch in
                ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_")
            }) else { return false }
        }
        return true
    }

    static func collectInstalledBundleIDs(
        appRoots: [URL],
        deadline: TimeInterval,
        budget: Double,
        entryLimit: Int,
        incomplete: inout [String]
    ) -> (ids: Set<String>, incomplete: Bool) {
        var ids: Set<String> = []
        var incompleteFlag = false
        var remaining = max(entryLimit, 0)
        var stopped = false
        let clock = ProcessInfo.processInfo

        func appendNote(_ note: String) {
            guard incomplete.count < 32, !incomplete.contains(note) else { return }
            incomplete.append(note)
        }

        for rootURL in appRoots {
            if stopped { break }
            if clock.systemUptime >= deadline {
                appendNote("扫描应用目录超过时间预算（\(Int(budget)) 秒），安装证据不完整")
                incompleteFlag = true
                break
            }
            let rootPath = rootURL.standardizedFileURL.path
            switch OptPath.openDirectory(root: rootPath, components: []) {
            case .missing:
                continue
            case .notRealDirectory:
                appendNote("某个固定应用目录是符号链接或非目录，未扫描")
                incompleteFlag = true
                continue
            case .unreadable:
                appendNote("某个固定应用目录无法读取")
                incompleteFlag = true
                continue
            case .opened(let fd):
                guard let stream = fdopendir(fd) else {
                    close(fd)
                    appendNote("某个固定应用目录无法读取")
                    incompleteFlag = true
                    continue
                }
                let streamFD = Darwin.dirfd(stream)
                defer { closedir(stream) }

                while true {
                    if clock.systemUptime >= deadline {
                        appendNote("扫描应用目录超过时间预算（\(Int(budget)) 秒），安装证据不完整")
                        incompleteFlag = true
                        stopped = true
                        break
                    }
                    errno = 0
                    guard let entry = readdir(stream) else {
                        if errno != 0 {
                            appendNote("某个固定应用目录读取失败")
                            incompleteFlag = true
                        }
                        break
                    }
                    let name = OptPath.entryName(entry)
                    if name == "." || name == ".." { continue }
                    if remaining <= 0 {
                        appendNote("应用目录达到条目上限（\(max(entryLimit, 0))），安装证据不完整")
                        incompleteFlag = true
                        stopped = true
                        break
                    }
                    remaining -= 1
                    guard name.lowercased().hasSuffix(".app") else { continue }

                    var info = stat()
                    let statResult = name.withCString { fstatat(streamFD, $0, &info, AT_SYMLINK_NOFOLLOW) }
                    guard statResult == 0, (info.st_mode & S_IFMT) == S_IFDIR else { continue }
                    let childPath = rootPath.hasSuffix("/") ? rootPath + name : rootPath + "/" + name
                    if let bundleID = optReadBundleIdentifier(at: childPath) {
                        ids.insert(bundleID)
                    }
                }
            }
        }
        return (ids, incompleteFlag)
    }
}

// MARK: - F152 损坏偏好配置只读检查

/// F152 · 损坏的第三方偏好配置只读检查。
///
/// 参考上游 `lib/optimize/maintenance.sh` 的 `fix_broken_preferences`：
/// - 只检查 `~/Library/Preferences` 与 `~/Library/Preferences/ByHost` 直属的
///   `*.plist` 普通文件；
/// - 跳过 `com.apple.*`、`.GlobalPreferences*`，以及 Preferences 根下的
///   `loginwindow.plist`；
/// - 只读普通文件，符号链接不跟随；不可读文件不算损坏，单独记入不完整；
/// - 使用系统属性列表解析器验证，失败只列为候选，不修复、不删除、不重置；
/// - 受文件大小、条目上限、候选上限与时间预算约束。
public enum BrokenPreferenceAudit {
    public struct Candidate: Identifiable, Equatable, Sendable {
        /// home 相对路径，稳定唯一。
        public let id: String
        public let path: String
        public let reason: String

        public init(id: String, path: String, reason: String) {
            self.id = id
            self.path = path
            self.reason = reason
        }
    }

    public struct Report: Equatable, Sendable {
        /// 实际读取并解析的候选文件数（含解析失败的）。
        public let scanned: Int
        public let candidates: [Candidate]
        public let incomplete: [String]

        public init(scanned: Int, candidates: [Candidate], incomplete: [String]) {
            self.scanned = scanned
            self.candidates = candidates
            self.incomplete = incomplete
        }
    }

    public static let note = "只读检查第三方偏好设置文件能否被系统属性列表解析器读取；跳过 Apple/系统偏好、符号链接与不可读文件，不修复、不删除、不重置任何偏好。"

    private static let maxFileBytes = 1024 * 1024
    private static let maxCandidates = 64

    private struct DirectorySpec {
        let relativeComponents: [String]
        let protectLoginWindow: Bool
        var relativePath: String { relativeComponents.joined(separator: "/") }
    }

    private static let specs: [DirectorySpec] = [
        DirectorySpec(relativeComponents: ["Library", "Preferences"], protectLoginWindow: true),
        DirectorySpec(relativeComponents: ["Library", "Preferences", "ByHost"], protectLoginWindow: false)
    ]

    /// 生产入口：只读检查当前用户 home 下的第三方偏好配置。
    public static func local(deadlineSeconds: Double = 4) -> Report {
        scan(root: FileManager.default.homeDirectoryForCurrentUser, deadlineSeconds: deadlineSeconds)
    }

    /// 测试注入入口：root 由调用方提供，不访问真实 HOME。
    static func scan(
        root: URL,
        deadlineSeconds: Double = 4,
        entryLimit: Int = 2000
    ) -> Report {
        let budget = max(deadlineSeconds, 0)
        let deadline = ProcessInfo.processInfo.systemUptime + budget
        let rootPath = root.standardizedFileURL.path
        let clock = ProcessInfo.processInfo
        var remaining = max(entryLimit, 0)
        var scanned = 0
        var candidates: [Candidate] = []
        var incomplete: [String] = []
        var stopped = false

        func appendNote(_ note: String) {
            guard incomplete.count < 32, !incomplete.contains(note) else { return }
            incomplete.append(note)
        }

        for spec in specs {
            if stopped { break }
            if clock.systemUptime >= deadline {
                appendNote("超过时间预算（\(Int(budget)) 秒），已停止检查")
                break
            }
            switch OptPath.openDirectory(root: rootPath, components: spec.relativeComponents) {
            case .missing:
                continue
            case .notRealDirectory:
                appendNote("跳过符号链接或非目录：\(spec.relativePath)")
                continue
            case .unreadable:
                appendNote("无法读取目录：\(spec.relativePath)")
                continue
            case .opened(let fd):
                guard let stream = fdopendir(fd) else {
                    close(fd)
                    appendNote("无法读取目录：\(spec.relativePath)")
                    continue
                }
                let streamFD = Darwin.dirfd(stream)
                defer { closedir(stream) }

                while true {
                    if clock.systemUptime >= deadline {
                        appendNote("超过时间预算（\(Int(budget)) 秒），已停止检查")
                        stopped = true
                        break
                    }
                    errno = 0
                    guard let entry = readdir(stream) else {
                        if errno != 0 { appendNote("读取目录失败：\(spec.relativePath)") }
                        break
                    }
                    let name = OptPath.entryName(entry)
                    if name == "." || name == ".." { continue }
                    if remaining <= 0 {
                        appendNote("达到条目上限（\(max(entryLimit, 0))），结果不完整")
                        stopped = true
                        break
                    }
                    remaining -= 1

                    guard name.hasSuffix(".plist") else { continue }
                    if name.hasPrefix("com.apple.")
                        || name.hasPrefix(".GlobalPreferences")
                        || (spec.protectLoginWindow && name == "loginwindow.plist") {
                        continue
                    }

                    let relative = spec.relativePath + "/" + name
                    var status = stat()
                    let statResult = name.withCString { fstatat(streamFD, $0, &status, AT_SYMLINK_NOFOLLOW) }
                    guard statResult == 0 else { continue }
                    let type = status.st_mode & S_IFMT
                    if type == S_IFLNK {
                        appendNote("跳过符号链接：\(relative)")
                        continue
                    }
                    guard type == S_IFREG else { continue }

                    let fileFD = name.withCString {
                        openat(streamFD, $0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
                    }
                    guard fileFD >= 0 else {
                        let code = errno
                        if code == ENOENT { continue }
                        appendNote("无法读取偏好文件：\(relative)")
                        continue
                    }
                    var fileInfo = stat()
                    guard fstat(fileFD, &fileInfo) == 0, fileInfo.st_mode & S_IFMT == S_IFREG else {
                        close(fileFD)
                        continue
                    }
                    guard fileInfo.st_size <= Int64(maxFileBytes) else {
                        close(fileFD)
                        appendNote("偏好文件超过读取上限：\(relative)")
                        continue
                    }
                    guard let data = optReadBounded(fd: fileFD, cap: maxFileBytes) else {
                        close(fileFD)
                        appendNote("无法读取偏好文件：\(relative)")
                        continue
                    }
                    close(fileFD)
                    scanned += 1

                    let valid = (try? PropertyListSerialization.propertyList(
                        from: data, options: [], format: nil
                    )) != nil
                    if !valid {
                        guard candidates.count < maxCandidates else {
                            appendNote("候选数量超过上限（\(maxCandidates)），部分候选未列出")
                            stopped = true
                            break
                        }
                        candidates.append(Candidate(id: relative, path: relative, reason: "无法解析"))
                    }
                }
            }
        }

        let sorted = candidates.sorted { $0.path < $1.path }
        return Report(scanned: scanned, candidates: sorted, incomplete: incomplete)
    }
}

// MARK: - F154 损坏共享文件列表只读检查

/// F154 · 最近使用与边栏共享文件列表只读检查。
///
/// 参考上游 `lib/optimize/tasks.sh` 的 `opt_shared_file_list_repair`：
/// - 递归扫描 `~/Library/Application Support/com.apple.sharedfilelist` 下的
///   `.sfl2`、`.sfl3`、`.sfl4` 普通文件，跳过路径中包含
///   `ApplicationRecentDocuments` 的最近使用列表（用户数据，不是缓存）；
/// - 符号链接与非常规文件不跟随；只读普通文件并验证属性列表是否可解析；
/// - 无法解析的文件只列为候选，不删除、不重建、不修改任何列表内容；
/// - 受目录深度、总条目、文件大小、候选数量与时间预算约束。
public enum SharedFileListAudit {
    public struct Candidate: Identifiable, Equatable, Sendable {
        /// home 相对路径，稳定唯一。
        public let id: String
        public let path: String
        public let reason: String

        public init(id: String, path: String, reason: String) {
            self.id = id
            self.path = path
            self.reason = reason
        }
    }

    public struct Report: Equatable, Sendable {
        public let scanned: Int
        public let candidates: [Candidate]
        public let incomplete: [String]

        public init(scanned: Int, candidates: [Candidate], incomplete: [String]) {
            self.scanned = scanned
            self.candidates = candidates
            self.incomplete = incomplete
        }
    }

    public static let rootComponents = ["Library", "Application Support", "com.apple.sharedfilelist"]
    public static let note = "只读检查共享文件列表（.sfl2/.sfl3/.sfl4，排除最近使用列表）能否被解析；不删除、不重建、不修改任何列表内容。"

    private static let maxFileBytes = 1024 * 1024
    private static let maxCandidates = 64

    /// 生产入口：只读检查当前用户 home 下的共享文件列表。
    public static func local(deadlineSeconds: Double = 3) -> Report {
        scan(root: FileManager.default.homeDirectoryForCurrentUser, deadlineSeconds: deadlineSeconds)
    }

    /// 测试注入入口：root 由调用方提供，不访问真实 HOME。
    static func scan(
        root: URL,
        deadlineSeconds: Double = 3,
        entryLimit: Int = 2000,
        maxDepth: Int = 8
    ) -> Report {
        let budget = max(deadlineSeconds, 0)
        let deadline = ProcessInfo.processInfo.systemUptime + budget
        let rootPath = root.standardizedFileURL.path
        let clock = ProcessInfo.processInfo
        let relativeRoot = rootComponents.joined(separator: "/")
        var remaining = max(entryLimit, 0)
        var scanned = 0
        var candidates: [Candidate] = []
        var incomplete: [String] = []
        var stopped = false
        var depthLimited = false

        func appendNote(_ note: String) {
            guard incomplete.count < 32, !incomplete.contains(note) else { return }
            incomplete.append(note)
        }

        let rootFD: Int32
        switch OptPath.openDirectory(root: rootPath, components: rootComponents) {
        case .missing:
            return Report(scanned: 0, candidates: [], incomplete: [])
        case .notRealDirectory:
            return Report(
                scanned: 0,
                candidates: [],
                incomplete: ["\(relativeRoot)：符号链接或非目录，未检查"]
            )
        case .unreadable:
            return Report(
                scanned: 0,
                candidates: [],
                incomplete: ["\(relativeRoot)：无法读取"]
            )
        case .opened(let fd):
            rootFD = fd
        }
        defer { close(rootFD) }

        func matchesFileListExtension(_ name: String) -> Bool {
            name.hasSuffix(".sfl2") || name.hasSuffix(".sfl3") || name.hasSuffix(".sfl4")
        }

        func walk(dirFD: Int32, relative: String, depth: Int) {
            guard !stopped else { return }
            if clock.systemUptime >= deadline {
                appendNote("超过时间预算（\(Int(budget)) 秒），已停止检查")
                stopped = true
                return
            }
            let duplicated = dup(dirFD)
            guard duplicated >= 0 else {
                appendNote("无法读取目录：\(relative)")
                return
            }
            guard let stream = fdopendir(duplicated) else {
                close(duplicated)
                appendNote("无法读取目录：\(relative)")
                return
            }
            let streamFD = Darwin.dirfd(stream)
            defer { closedir(stream) }

            while true {
                if clock.systemUptime >= deadline {
                    appendNote("超过时间预算（\(Int(budget)) 秒），已停止检查")
                    stopped = true
                    return
                }
                errno = 0
                guard let entry = readdir(stream) else {
                    if errno != 0 { appendNote("读取目录失败：\(relative)") }
                    return
                }
                let name = OptPath.entryName(entry)
                if name == "." || name == ".." { continue }
                if remaining <= 0 {
                    appendNote("达到条目上限（\(max(entryLimit, 0))），结果不完整")
                    stopped = true
                    return
                }
                remaining -= 1

                let childRelative = relative + "/" + name
                var status = stat()
                let statResult = name.withCString { fstatat(streamFD, $0, &status, AT_SYMLINK_NOFOLLOW) }
                guard statResult == 0 else { continue }
                let type = status.st_mode & S_IFMT
                if type == S_IFLNK {
                    if matchesFileListExtension(name) {
                        appendNote("跳过符号链接：\(childRelative)")
                    }
                    continue
                }
                if type == S_IFDIR {
                    guard depth < maxDepth else {
                        if !depthLimited {
                            appendNote("超过目录深度上限（\(maxDepth)），部分目录未检查")
                            depthLimited = true
                        }
                        continue
                    }
                    let childFD = name.withCString {
                        openat(streamFD, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
                    }
                    guard childFD >= 0 else {
                        appendNote("无法读取目录：\(childRelative)")
                        continue
                    }
                    walk(dirFD: childFD, relative: childRelative, depth: depth + 1)
                    close(childFD)
                    if stopped { return }
                    continue
                }
                guard type == S_IFREG, matchesFileListExtension(name) else { continue }
                if childRelative.contains("ApplicationRecentDocuments") { continue }

                let fileFD = name.withCString {
                    openat(streamFD, $0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
                }
                guard fileFD >= 0 else {
                    let code = errno
                    if code == ENOENT { continue }
                    appendNote("无法读取列表文件：\(childRelative)")
                    continue
                }
                var fileInfo = stat()
                guard fstat(fileFD, &fileInfo) == 0, fileInfo.st_mode & S_IFMT == S_IFREG else {
                    close(fileFD)
                    continue
                }
                guard fileInfo.st_size <= Int64(maxFileBytes) else {
                    close(fileFD)
                    appendNote("列表文件超过读取上限：\(childRelative)")
                    continue
                }
                guard let data = optReadBounded(fd: fileFD, cap: maxFileBytes) else {
                    close(fileFD)
                    appendNote("无法读取列表文件：\(childRelative)")
                    continue
                }
                close(fileFD)
                scanned += 1

                let valid = (try? PropertyListSerialization.propertyList(
                    from: data, options: [], format: nil
                )) != nil
                if !valid {
                    guard candidates.count < maxCandidates else {
                        appendNote("候选数量超过上限（\(maxCandidates)），部分候选未列出")
                        stopped = true
                        return
                    }
                    candidates.append(Candidate(id: childRelative, path: childRelative, reason: "无法解析"))
                }
            }
        }

        walk(dirFD: rootFD, relative: relativeRoot, depth: 0)
        let sorted = candidates.sorted { $0.path < $1.path }
        return Report(scanned: scanned, candidates: sorted, incomplete: incomplete)
    }
}

// MARK: - F140 旧版休眠与磁盘镜像校验覆写只读检查

/// F140 · App Nap 与磁盘镜像校验旧版覆写只读检查。
///
/// 参考上游 `lib/optimize/tasks.sh` 的 `opt_legacy_overrides_audit`：
/// - 只读解析 `~/Library/Preferences/.GlobalPreferences.plist` 的
///   `NSAppSleepDisabled`，以及 `~/Library/Preferences/com.apple.frameworks.diskimages.plist`
///   的 `skip-verify`、`skip-verify-locked`、`skip-verify-remote`；
/// - 只有显式真值（布尔 true、整数 1、字符串 1/true/yes 大小写不敏感）才算发现，
///   缺失、假值、空字符串不算覆写；
/// - 不调用 `defaults delete`，不修改、不删除任何偏好键；符号链接不跟随，
///   无法解析或不可读的偏好文件记入不完整，不误报为不存在。
public enum LegacyOverridesAudit {
    public enum FindingKind: String, Equatable, Sendable {
        case appNapDisabled
        case diskImageSkipVerify
        case diskImageSkipVerifyLocked
        case diskImageSkipVerifyRemote

        public var label: String {
            switch self {
            case .appNapDisabled: return "App Nap 已全局关闭（NSAppSleepDisabled）"
            case .diskImageSkipVerify: return "磁盘镜像校验被跳过（skip-verify）"
            case .diskImageSkipVerifyLocked: return "锁定磁盘镜像校验被跳过（skip-verify-locked）"
            case .diskImageSkipVerifyRemote: return "远程磁盘镜像校验被跳过（skip-verify-remote）"
            }
        }

        public var key: String {
            switch self {
            case .appNapDisabled: return "NSAppSleepDisabled"
            case .diskImageSkipVerify: return "skip-verify"
            case .diskImageSkipVerifyLocked: return "skip-verify-locked"
            case .diskImageSkipVerifyRemote: return "skip-verify-remote"
            }
        }
    }

    public struct Finding: Identifiable, Equatable, Sendable {
        public let id: String
        public let kind: FindingKind
        public let label: String
        /// 相对 home 的固定偏好文件路径。
        public let preferencePath: String
        public let key: String

        public init(id: String, kind: FindingKind, label: String, preferencePath: String, key: String) {
            self.id = id
            self.kind = kind
            self.label = label
            self.preferencePath = preferencePath
            self.key = key
        }
    }

    public struct Report: Equatable, Sendable {
        public let findings: [Finding]
        /// 成功读取并解析的偏好文件（home 相对路径）。
        public let checkedFiles: [String]
        public let incomplete: [String]

        public init(findings: [Finding], checkedFiles: [String], incomplete: [String]) {
            self.findings = findings
            self.checkedFiles = checkedFiles
            self.incomplete = incomplete
        }
    }

    public static let note = "只读检查旧工具遗留的 App Nap 与磁盘镜像校验偏好；不删除、不修改任何偏好设置。"

    private static let globalPreferencesPath = "Library/Preferences/.GlobalPreferences.plist"
    private static let diskImagesPreferencesPath = "Library/Preferences/com.apple.frameworks.diskimages.plist"
    private static let maxPlistBytes = 512 * 1024

    /// 生产入口：只读检查当前用户 home 下的固定偏好文件。
    public static func local() -> Report {
        scan(root: FileManager.default.homeDirectoryForCurrentUser)
    }

    /// 测试注入入口：root 由调用方提供，不访问真实 HOME 或系统偏好。
    static func scan(root: URL) -> Report {
        let rootPath = root.standardizedFileURL.path
        var findings: [Finding] = []
        var checkedFiles: [String] = []
        var incomplete: [String] = []

        func loadDictionary(relative: String) -> [String: Any]? {
            switch optReadFile(rootPath: rootPath, relative: relative, maxBytes: maxPlistBytes) {
            case .missing:
                return nil
            case .notRealDirectory:
                incomplete.append("跳过符号链接或非目录：\(relative)")
                return nil
            case .unreadable:
                incomplete.append("无法读取偏好文件：\(relative)")
                return nil
            case .tooLarge:
                incomplete.append("偏好文件超过读取上限：\(relative)")
                return nil
            case .data(let data):
                guard let parsed = try? PropertyListSerialization.propertyList(
                    from: data, options: [], format: nil
                ), let dictionary = parsed as? [String: Any] else {
                    incomplete.append("偏好文件无法解析：\(relative)")
                    return nil
                }
                checkedFiles.append(relative)
                return dictionary
            }
        }

        if let global = loadDictionary(relative: globalPreferencesPath),
           isTruthy(global[FindingKind.appNapDisabled.key]) {
            findings.append(Finding(
                id: FindingKind.appNapDisabled.rawValue,
                kind: .appNapDisabled,
                label: FindingKind.appNapDisabled.label,
                preferencePath: globalPreferencesPath,
                key: FindingKind.appNapDisabled.key
            ))
        }

        if let diskImages = loadDictionary(relative: diskImagesPreferencesPath) {
            for kind in [FindingKind.diskImageSkipVerify, .diskImageSkipVerifyLocked, .diskImageSkipVerifyRemote] {
                guard isTruthy(diskImages[kind.key]) else { continue }
                findings.append(Finding(
                    id: kind.rawValue,
                    kind: kind,
                    label: kind.label,
                    preferencePath: diskImagesPreferencesPath,
                    key: kind.key
                ))
            }
        }

        return Report(findings: findings, checkedFiles: checkedFiles, incomplete: incomplete)
    }

    static func isTruthy(_ value: Any?) -> Bool {
        guard let value else { return false }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue
            }
            return number.doubleValue == 1.0
        }
        if let text = value as? String {
            let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return normalized == "1" || normalized == "true" || normalized == "yes"
        }
        return false
    }
}

// MARK: - F145 已挂载磁盘镜像只读盘点

/// F145 · 已挂载磁盘镜像只读盘点。
///
/// 参考上游 `lib/optimize/diagnostics.sh` 的 `opt_diag_parse_image_mount_pairs`：
/// - 仅以只读方式运行 `/usr/bin/hdiutil info`（超时 4 秒、输出上限 1 MB），
///   不调用 `hdiutil detach`/`attach`、不弹出或卸载任何卷；
/// - 解析 `====` 分隔的镜像块、`image-path : ...` 与 `/dev/disk*` 挂载行，
///   只收录有真实挂载点的镜像，不把 `image-alias`/`icon-path` 等路径当作挂载点；
/// - 标记系统托管（`/System/`、`/Library/Apple/`、CoreSimulator 等）与可复核候选
///   （非系统托管、挂载在 `/Volumes/` 下、镜像扩展名属于 dmg/iso/img/cdr/sparseimage/sparsebundle）；
/// - 不判断闲置时长，不给出自动弹出结论；工具失败、超时、取消保守标记不可用。
public enum MountedDiskImageAudit {
    public struct MountedImage: Identifiable, Equatable, Sendable {
        /// 镜像路径，稳定唯一。
        public let id: String
        public let imagePath: String
        public let mountPaths: [String]
        public let isSystemManaged: Bool
        /// 可复核候选（非系统托管、/Volumes 下、镜像扩展名匹配）；不代表闲置或可弹出。
        public let isDetachCandidate: Bool

        public init(
            id: String,
            imagePath: String,
            mountPaths: [String],
            isSystemManaged: Bool,
            isDetachCandidate: Bool
        ) {
            self.id = id
            self.imagePath = imagePath
            self.mountPaths = mountPaths
            self.isSystemManaged = isSystemManaged
            self.isDetachCandidate = isDetachCandidate
        }
    }

    public struct Report: Equatable, Sendable {
        public let available: Bool
        public let reason: String?
        public let images: [MountedImage]

        public init(available: Bool, reason: String?, images: [MountedImage]) {
            self.available = available
            self.reason = reason
            self.images = images
        }
    }

    public static let note = "只读列出 hdiutil info 报告的已挂载磁盘镜像与挂载点，并标记系统托管及可复核候选；不判断闲置时长、不弹出、不卸载任何卷。"

    private static let maxOutputBytes: UInt64 = 1024 * 1024
    private static let detachableExtensions: Set<String> = [
        "dmg", "iso", "img", "cdr", "sparseimage", "sparsebundle"
    ]

    typealias CommandRunner = @Sendable (
        _ executable: URL,
        _ arguments: [String],
        _ timeout: TimeInterval,
        _ cap: UInt64,
        _ environment: [String]
    ) async throws -> BoundedReadCommand.Result

    /// 生产入口：只读运行 hdiutil info 并解析结果。
    public static func local(deadlineSeconds: Double = 4) async -> Report {
        await scan(deadlineSeconds: deadlineSeconds) { executable, arguments, timeout, cap, environment in
            try await BoundedReadCommand.run(
                executable,
                arguments: arguments,
                timeout: timeout,
                cap: cap,
                environment: environment
            )
        }
    }

    /// 测试注入入口：不执行真实 hdiutil。
    static func scan(
        deadlineSeconds: Double = 4,
        runner: @escaping CommandRunner
    ) async -> Report {
        if Task.isCancelled {
            return Report(available: false, reason: "检查已取消", images: [])
        }
        let budget = max(deadlineSeconds, 0)
        let deadline = ProcessInfo.processInfo.systemUptime + budget
        guard deadline > ProcessInfo.processInfo.systemUptime else {
            return Report(available: false, reason: "检查时间预算已耗尽", images: [])
        }

        let result: BoundedReadCommand.Result
        do {
            result = try await runner(
                URL(fileURLWithPath: "/usr/bin/hdiutil"),
                ["info"],
                4,
                maxOutputBytes,
                []
            )
        } catch is CancellationError {
            return Report(available: false, reason: "检查已取消", images: [])
        } catch CLIError.timeout {
            return Report(available: false, reason: "检查超时", images: [])
        } catch CLIError.tooLarge {
            return Report(available: false, reason: "返回结果超出上限", images: [])
        } catch {
            return Report(available: false, reason: "hdiutil 不可用或返回失败", images: [])
        }

        if Task.isCancelled {
            return Report(available: false, reason: "检查已取消", images: [])
        }
        guard result.status == 0, result.stderr.isEmpty else {
            return Report(available: false, reason: "hdiutil 返回失败", images: [])
        }
        guard let text = String(data: result.stdout, encoding: .utf8) else {
            return Report(available: false, reason: "返回结果无法识别", images: [])
        }
        return Report(available: true, reason: nil, images: parseInfo(text))
    }

    static func parseInfo(_ text: String) -> [MountedImage] {
        var orderedImages: [String] = []
        var mountsByImage: [String: [String]] = [:]
        var currentImage: String?

        func flush() {
            currentImage = nil
        }

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty, trimmed.allSatisfy({ $0 == "=" }) {
                flush()
                continue
            }
            if let colon = line.firstIndex(of: ":") {
                let prefix = line[..<colon].trimmingCharacters(in: .whitespaces)
                if prefix == "image-path" {
                    let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    if !value.isEmpty {
                        if mountsByImage[value] == nil {
                            orderedImages.append(value)
                            mountsByImage[value] = []
                        }
                        currentImage = value
                    }
                    continue
                }
            }
            guard line.hasPrefix("/dev/disk"),
                  let image = currentImage else { continue }
            guard let range = line.range(of: " /", options: .backwards) else { continue }
            let mount = String(line[range.lowerBound...]).trimmingCharacters(in: .whitespaces)
            guard mount.hasPrefix("/"), !mount.isEmpty else { continue }
            var mounts = mountsByImage[image] ?? []
            if !mounts.contains(mount) {
                mounts.append(mount)
                mountsByImage[image] = mounts
            }
        }

        return orderedImages.compactMap { imagePath in
            guard let mounts = mountsByImage[imagePath], !mounts.isEmpty else { return nil }
            let lowered = imagePath.lowercased()
            let ext = (lowered as NSString).pathExtension
            let allSystemManaged = mounts.allSatisfy { isSystemManaged(imagePath: imagePath, mountPath: $0) }
            let hasCandidate = mounts.contains { mount in
                !isSystemManaged(imagePath: imagePath, mountPath: mount)
                    && mount.hasPrefix("/Volumes/")
                    && detachableExtensions.contains(ext)
            }
            return MountedImage(
                id: imagePath,
                imagePath: imagePath,
                mountPaths: mounts,
                isSystemManaged: allSystemManaged,
                isDetachCandidate: hasCandidate
            )
        }
    }

    static func isSystemManaged(imagePath: String, mountPath: String) -> Bool {
        if imagePath.hasPrefix("/System/")
            || imagePath.hasPrefix("/Library/Apple/")
            || imagePath.hasPrefix("/private/var/run/com.apple.security.cryptexd/") {
            return true
        }
        if mountPath.hasPrefix("/Library/Developer/CoreSimulator/Volumes/")
            || mountPath.hasPrefix("/private/var/run/com.apple.security.cryptexd/") {
            return true
        }
        return false
    }
}

// MARK: - F150 / F151 快速查看与图标缓存只读盘点

/// F150 / F151 · 快速查看缩略图与图标服务缓存只读盘点。
///
/// 参考上游 `lib/optimize/tasks.sh` 的 `opt_cache_refresh` 固定缓存目标：
/// - `~/Library/Caches/com.apple.QuickLook.thumbnailcache`（F150 缩略图缓存）
/// - `~/Library/Caches/com.apple.iconservices.store`（F151 图标服务存储）
/// - `~/Library/Caches/com.apple.iconservices`（F151 图标服务缓存）
///   ；
/// - 只读统计目标是否存在与递归普通文件逻辑大小，不清理缓存、不调用
///   `qlmanage -r cache` / `qlmanage -r`，也不重建或刷新任何缩略图；
/// - 符号链接、非常规文件、不可读目录、深度/条目/时间上限都使大小为已测下界
///   并标记部分；不把未测到当作零。
public enum QuickLookCacheAudit {
    public struct Target: Identifiable, Equatable, Sendable {
        /// 相对 home 的固定路径，稳定唯一。
        public let id: String
        public let label: String
        /// 归属条目：`F150` 或 `F151`。
        public let role: String
        public let exists: Bool
        /// 递归普通文件逻辑大小；不存在、不可读或未检查时为 nil，部分结果为已测下界。
        public let logicalBytes: UInt64?
        public let isPartial: Bool
        /// 不可用或部分原因；正常时为 nil。
        public let note: String?

        public init(
            id: String,
            label: String,
            role: String,
            exists: Bool,
            logicalBytes: UInt64?,
            isPartial: Bool,
            note: String?
        ) {
            self.id = id
            self.label = label
            self.role = role
            self.exists = exists
            self.logicalBytes = logicalBytes
            self.isPartial = isPartial
            self.note = note
        }
    }

    public struct Report: Equatable, Sendable {
        public let targets: [Target]
        public let incomplete: [String]

        public init(targets: [Target], incomplete: [String]) {
            self.targets = targets
            self.incomplete = incomplete
        }
    }

    public static let note = "只读统计快速查看缩略图与图标服务缓存的逻辑大小；不清理缓存、不调用 qlmanage 重建或刷新。"

    private struct Spec {
        let label: String
        let role: String
        let relative: String
    }

    private static let specs: [Spec] = [
        Spec(
            label: "快速查看缩略图缓存",
            role: "F150",
            relative: "Library/Caches/com.apple.QuickLook.thumbnailcache"
        ),
        Spec(
            label: "图标服务存储",
            role: "F151",
            relative: "Library/Caches/com.apple.iconservices.store"
        ),
        Spec(
            label: "图标服务缓存",
            role: "F151",
            relative: "Library/Caches/com.apple.iconservices"
        )
    ]

    private static let maxDepth = 32

    /// 生产入口：只读统计当前用户 home 下的固定缓存目标。
    public static func local(deadlineSeconds: Double = 4) -> Report {
        scan(root: FileManager.default.homeDirectoryForCurrentUser, deadlineSeconds: deadlineSeconds)
    }

    /// 测试注入入口：root 由调用方提供，不访问真实 HOME。
    static func scan(
        root: URL,
        deadlineSeconds: Double = 4,
        entryLimit: Int = 20000
    ) -> Report {
        let budget = max(deadlineSeconds, 0)
        let deadline = ProcessInfo.processInfo.systemUptime + budget
        let rootPath = root.standardizedFileURL.path
        let clock = ProcessInfo.processInfo
        var remaining = max(entryLimit, 0)
        var targets: [Target] = []
        var incomplete: [String] = []
        var deadlineHit = false

        func appendNote(_ note: String) {
            guard incomplete.count < 32, !incomplete.contains(note) else { return }
            incomplete.append(note)
        }

        for spec in specs {
            if clock.systemUptime >= deadline {
                deadlineHit = true
                appendNote("超过时间预算（\(Int(budget)) 秒），已停止检查")
                targets.append(Target(
                    id: spec.relative,
                    label: spec.label,
                    role: spec.role,
                    exists: false,
                    logicalBytes: nil,
                    isPartial: true,
                    note: "超过时间预算，未检查"
                ))
                continue
            }
            let absolute = rootPath + "/" + spec.relative
            var status = stat()
            if lstat(absolute, &status) != 0 {
                let code = errno
                if code == ENOENT || code == ENOTDIR {
                    targets.append(Target(
                        id: spec.relative, label: spec.label, role: spec.role,
                        exists: false, logicalBytes: nil, isPartial: false, note: nil
                    ))
                } else {
                    appendNote("\(spec.label)：无法读取路径信息")
                    targets.append(Target(
                        id: spec.relative, label: spec.label, role: spec.role,
                        exists: false, logicalBytes: nil, isPartial: true, note: "无法读取路径信息"
                    ))
                }
                continue
            }
            let type = status.st_mode & S_IFMT
            if type == S_IFREG {
                targets.append(Target(
                    id: spec.relative, label: spec.label, role: spec.role,
                    exists: true, logicalBytes: UInt64(max(0, status.st_size)),
                    isPartial: false, note: nil
                ))
                continue
            }
            guard type == S_IFDIR else {
                appendNote("\(spec.label)：是符号链接或非常规文件，未跟随")
                targets.append(Target(
                    id: spec.relative, label: spec.label, role: spec.role,
                    exists: false, logicalBytes: nil, isPartial: true,
                    note: "是符号链接或非常规文件，未跟随"
                ))
                continue
            }
            let rootFD = absolute.withCString {
                Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            }
            guard rootFD >= 0 else {
                appendNote("\(spec.label)：无法读取目录")
                targets.append(Target(
                    id: spec.relative, label: spec.label, role: spec.role,
                    exists: true, logicalBytes: nil, isPartial: true, note: "无法读取目录"
                ))
                continue
            }

            var bytes: UInt64 = 0
            var links = 0
            var special = 0
            var unreadableDirs = 0
            var unreadableEntries = 0
            var depthLimited = 0
            var limitHit = false
            var targetDeadlineHit = false

            func walk(dirFD: Int32, depth: Int) {
                guard !limitHit, !targetDeadlineHit else { return }
                if clock.systemUptime >= deadline {
                    targetDeadlineHit = true
                    return
                }
                guard depth <= maxDepth else {
                    depthLimited += 1
                    return
                }
                let duplicated = dup(dirFD)
                guard duplicated >= 0 else {
                    unreadableDirs += 1
                    return
                }
                guard let stream = fdopendir(duplicated) else {
                    close(duplicated)
                    unreadableDirs += 1
                    return
                }
                let streamFD = Darwin.dirfd(stream)
                defer { closedir(stream) }

                while true {
                    if clock.systemUptime >= deadline {
                        targetDeadlineHit = true
                        return
                    }
                    errno = 0
                    guard let entry = readdir(stream) else {
                        if errno != 0 { unreadableDirs += 1 }
                        return
                    }
                    let name = OptPath.entryName(entry)
                    if name == "." || name == ".." { continue }
                    if remaining <= 0 {
                        limitHit = true
                        return
                    }
                    remaining -= 1

                    var info = stat()
                    let statResult = name.withCString { fstatat(streamFD, $0, &info, AT_SYMLINK_NOFOLLOW) }
                    guard statResult == 0 else {
                        unreadableEntries += 1
                        continue
                    }
                    let entryType = info.st_mode & S_IFMT
                    if entryType == S_IFLNK {
                        links += 1
                        continue
                    }
                    if entryType == S_IFREG {
                        let (sum, overflow) = bytes.addingReportingOverflow(UInt64(max(0, info.st_size)))
                        bytes = overflow ? UInt64.max : sum
                        continue
                    }
                    if entryType == S_IFDIR {
                        if depth >= maxDepth {
                            depthLimited += 1
                            continue
                        }
                        let childFD = name.withCString {
                            openat(streamFD, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
                        }
                        guard childFD >= 0 else {
                            unreadableDirs += 1
                            continue
                        }
                        walk(dirFD: childFD, depth: depth + 1)
                        close(childFD)
                        if limitHit || targetDeadlineHit { return }
                        continue
                    }
                    special += 1
                }
            }

            walk(dirFD: rootFD, depth: 0)
            close(rootFD)

            let partial = links > 0 || special > 0 || unreadableDirs > 0 || unreadableEntries > 0
                || depthLimited > 0 || limitHit || targetDeadlineHit
            var reasonParts: [String] = []
            if links > 0 { reasonParts.append("跳过 \(links) 个符号链接") }
            if special > 0 { reasonParts.append("跳过 \(special) 个非常规文件") }
            if unreadableDirs > 0 { reasonParts.append("\(unreadableDirs) 个目录不可读") }
            if unreadableEntries > 0 { reasonParts.append("\(unreadableEntries) 个条目不可读") }
            if depthLimited > 0 { reasonParts.append("超过目录深度上限") }
            if limitHit { reasonParts.append("达到条目上限") }
            if targetDeadlineHit {
                reasonParts.append("超过时间预算")
                deadlineHit = true
            }
            if partial {
                appendNote("\(spec.label)：\(reasonParts.joined(separator: "、"))，大小为已测下界")
            }
            targets.append(Target(
                id: spec.relative,
                label: spec.label,
                role: spec.role,
                exists: true,
                logicalBytes: bytes,
                isPartial: partial,
                note: partial ? reasonParts.joined(separator: "；") : nil
            ))
        }
        _ = deadlineHit
        return Report(targets: targets, incomplete: incomplete)
    }
}

// MARK: - F147 打开方式失效注册只读检查

/// F147 · 打开方式失效注册只读检查。
///
/// 只读解析 `~/Library/Preferences/com.apple.LaunchServices/com.apple.launchservices.secure.plist`
/// 的 `LSHandlers`，不写回 LaunchServices 注册、不卸载任何仍存在的应用：
/// - 从每条注册记录提取 `LSHandlerRoleAll`、`LSHandlerRoleViewer`、`LSHandlerRoleEditor`
///   的角色 Bundle ID，以及 `LSHandlerContentType` / `LSHandlerURLScheme` 标识；
/// - 保留 `com.apple.*`、`System.*`、非反向域名形状（如 `Viewer`）与无法识别的角色；
/// - 只对形状像应用的 Bundle ID，在固定应用目录直接 `.app` 包中核对
///   `CFBundleIdentifier` 证据；未发现证据的列为待复核候选；
/// - 应用目录扫描不完整时不列出候选；不跟随符号链接，不修改任何注册项。
public enum OpenWithRegistrationAudit {
    public struct Candidate: Identifiable, Equatable, Sendable {
        public let id: String
        public let bundleID: String
        /// 关联的内容类型或 URL Scheme 标识（去重保序）。
        public let handlerKeys: [String]

        public init(id: String, bundleID: String, handlerKeys: [String]) {
            self.id = id
            self.bundleID = bundleID
            self.handlerKeys = handlerKeys
        }
    }

    public struct Report: Equatable, Sendable {
        public let available: Bool
        public let reason: String?
        public let candidates: [Candidate]
        public let checkedHandlers: Int
        public let keptHandlers: Int
        public let appScanIncomplete: Bool
        public let incomplete: [String]

        public init(
            available: Bool,
            reason: String?,
            candidates: [Candidate],
            checkedHandlers: Int,
            keptHandlers: Int,
            appScanIncomplete: Bool,
            incomplete: [String]
        ) {
            self.available = available
            self.reason = reason
            self.candidates = candidates
            self.checkedHandlers = checkedHandlers
            self.keptHandlers = keptHandlers
            self.appScanIncomplete = appScanIncomplete
            self.incomplete = incomplete
        }
    }

    public static let preferenceRelativePath = "Library/Preferences/com.apple.LaunchServices/com.apple.launchservices.secure.plist"
    public static let note = "只读解析 LaunchServices 打开方式注册，仅列出形状像应用且在固定应用目录未发现安装证据的注册目标供复核；不修改打开方式、不卸载任何应用。"

    private static let maxPlistBytes = 1024 * 1024
    private static let roleKeys = ["LSHandlerRoleAll", "LSHandlerRoleViewer", "LSHandlerRoleEditor"]
    private static let identifierKeys = ["LSHandlerContentType", "LSHandlerURLScheme"]

    /// 生产入口：只读检查当前用户 home 下的打开方式注册。
    public static func local(deadlineSeconds: Double = 3) -> Report {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let appRoots = [
            home.appendingPathComponent("Applications", isDirectory: true),
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/Applications/Utilities", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true)
        ]
        return scan(root: home, appRoots: appRoots, deadlineSeconds: deadlineSeconds)
    }

    /// 测试注入入口：root 与应用目录列表都由调用方提供，不访问真实 HOME 或系统目录。
    static func scan(
        root: URL,
        appRoots: [URL],
        deadlineSeconds: Double = 3,
        entryLimit: Int = 300
    ) -> Report {
        let rootPath = root.standardizedFileURL.path
        let budget = max(deadlineSeconds, 0)
        let deadline = ProcessInfo.processInfo.systemUptime + budget

        let handlers: [[String: Any]]
        switch optReadFile(rootPath: rootPath, relative: preferenceRelativePath, maxBytes: maxPlistBytes) {
        case .missing:
            return Report(
                available: true, reason: nil, candidates: [],
                checkedHandlers: 0, keptHandlers: 0, appScanIncomplete: false, incomplete: []
            )
        case .notRealDirectory:
            return unavailable("打开方式注册路径是符号链接或非目录，未跟随")
        case .unreadable:
            return unavailable("无法读取打开方式注册文件")
        case .tooLarge:
            return unavailable("打开方式注册文件超过读取上限")
        case .data(let data):
            guard let parsed = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil
            ), let dictionary = parsed as? [String: Any] else {
                return unavailable("打开方式注册文件无法解析")
            }
            guard let rawHandlers = dictionary["LSHandlers"] else {
                return Report(
                    available: true, reason: nil, candidates: [],
                    checkedHandlers: 0, keptHandlers: 0, appScanIncomplete: false, incomplete: []
                )
            }
            guard let array = rawHandlers as? [Any] else {
                return unavailable("打开方式注册列表格式异常")
            }
            var collected: [[String: Any]] = []
            collected.reserveCapacity(array.count)
            for element in array {
                if let item = element as? [String: Any] {
                    collected.append(item)
                }
            }
            handlers = collected
        }

        var orderedAppShaped: [String] = []
        var seenAppShaped: Set<String> = []
        var keysByBundleID: [String: [String]] = [:]
        var entryHasCandidateRole: [Int: Bool] = [:]

        for (index, handler) in handlers.enumerated() {
            let identifier = identifierKeys.compactMap { handler[$0] as? String }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? "未标注处理器标识"
            var hasCandidateRole = false
            for roleKey in roleKeys {
                guard let raw = handler[roleKey] as? String else { continue }
                let role = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !role.isEmpty else { continue }
                if role.hasPrefix("System.") || role.hasPrefix("com.apple.") || !SpotlightRuleAudit.isAppShapedRule(role) {
                    continue
                }
                if seenAppShaped.insert(role).inserted {
                    orderedAppShaped.append(role)
                }
                var keys = keysByBundleID[role] ?? []
                if !keys.contains(identifier) { keys.append(identifier) }
                keysByBundleID[role] = keys
                hasCandidateRole = true
            }
            entryHasCandidateRole[index] = hasCandidateRole
        }

        var incomplete: [String] = []
        var appScanIncomplete = false
        var installedIDs: Set<String> = []
        if !orderedAppShaped.isEmpty {
            let outcome = SpotlightRuleAudit.collectInstalledBundleIDs(
                appRoots: appRoots,
                deadline: deadline,
                budget: budget,
                entryLimit: entryLimit,
                incomplete: &incomplete
            )
            installedIDs = outcome.ids
            appScanIncomplete = outcome.incomplete
        }

        var candidates: [Candidate] = []
        var candidateIDSet: Set<String> = []
        if appScanIncomplete {
            // 安装证据不完整：不把未发现当成失效注册。
        } else {
            for bundleID in orderedAppShaped where !installedIDs.contains(bundleID) {
                candidateIDSet.insert(bundleID)
                candidates.append(Candidate(
                    id: bundleID,
                    bundleID: bundleID,
                    handlerKeys: keysByBundleID[bundleID] ?? []
                ))
            }
        }

        var keptHandlers = 0
        for index in handlers.indices {
            let hadCandidate = entryHasCandidateRole[index] == true
            if hadCandidate {
                let handler = handlers[index]
                var hasReportedRole = false
                for roleKey in roleKeys {
                    guard let raw = handler[roleKey] as? String else { continue }
                    let role = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if candidateIDSet.contains(role) { hasReportedRole = true; break }
                }
                if !hasReportedRole { keptHandlers += 1 }
            } else {
                keptHandlers += 1
            }
        }

        return Report(
            available: true,
            reason: nil,
            candidates: candidates,
            checkedHandlers: handlers.count,
            keptHandlers: keptHandlers,
            appScanIncomplete: appScanIncomplete,
            incomplete: incomplete
        )
    }

    private static func unavailable(_ reason: String) -> Report {
        Report(
            available: false, reason: reason, candidates: [],
            checkedHandlers: 0, keptHandlers: 0, appScanIncomplete: false, incomplete: []
        )
    }
}

// MARK: - F148 30 天前通知记录只读统计

/// F148 · Notification Center 通知记录只读统计。
///
/// 参考上游 `resolve_notification_center_db` 与 `opt_notification_cleanup`：
/// - 首选 `~/Library/Group Containers/group.com.apple.usernoted/db2/db`，
///   缺失时回退到调用方提供的旧版 `DARWIN_USER_DIR/com.apple.notificationcenter/db2/db`；
/// - 只以 `sqlite3 -readonly` 统计 `record` 表中 `delivered_date` 早于 30 天
///   （Cocoa 时间戳，换算自 2001-01-01）的条数，只解析数字；
/// - 只读数据库文件大小并标记是否达到上游 50 MB 清理阈值；不读取通知内容、
///   不删除记录、不 VACUUM、不重启通知中心；
/// - 缺失、符号链接、非普通文件、不可读、工具失败、超时、非数字输出或取消保守处理。
public enum NotificationHistoryAudit {
    public enum State: Equatable, Sendable {
        case databaseMissing
        case unavailable(String)
        case available(databaseBytes: UInt64, oldRecordCount: Int, overSizeThreshold: Bool)
    }

    public struct Report: Equatable, Sendable {
        public let state: State
        /// 相对 home 的首选路径，或旧版 `DARWIN_USER_DIR` 占位说明；不含宿主绝对路径。
        public let databasePath: String

        public init(state: State, databasePath: String = NotificationHistoryAudit.groupDatabaseRelativePath) {
            self.state = state
            self.databasePath = databasePath
        }
    }

    public static let groupDatabaseRelativePath = "Library/Group Containers/group.com.apple.usernoted/db2/db"
    public static let alternateDatabaseLabel = "DARWIN_USER_DIR/com.apple.notificationcenter/db2/db"
    public static let sizeThresholdBytes: UInt64 = 50 * 1024 * 1024
    public static let note = "只读统计 Notification Center 数据库大小与 30 天前已送达通知条数；不读取通知内容、不删除记录、不 VACUUM、不重启通知中心。"

    private static let query = "SELECT COUNT(*) FROM record WHERE delivered_date < strftime('%s','now','-30 days') - strftime('%s','2001-01-01');"
    private static let maxOutputBytes: UInt64 = 64 * 1024

    typealias CommandRunner = @Sendable (
        _ executable: URL,
        _ arguments: [String],
        _ timeout: TimeInterval,
        _ cap: UInt64,
        _ environment: [String]
    ) async throws -> BoundedReadCommand.Result

    /// 生产入口：只读统计当前用户通知数据库。
    public static func local(deadlineSeconds: Double = 3) async -> Report {
        let alternate = notificationCenterDarwinPath()
        return await scan(
            root: FileManager.default.homeDirectoryForCurrentUser,
            alternateDatabasePath: alternate,
            deadlineSeconds: deadlineSeconds
        ) { executable, arguments, timeout, cap, environment in
            try await BoundedReadCommand.run(
                executable,
                arguments: arguments,
                timeout: timeout,
                cap: cap,
                environment: environment
            )
        }
    }

    /// 测试注入入口：root、旧版路径与 runner 都由调用方提供。
    static func scan(
        root: URL,
        alternateDatabasePath: URL? = nil,
        deadlineSeconds: Double = 3,
        runner: @escaping CommandRunner
    ) async -> Report {
        if Task.isCancelled {
            return Report(state: .unavailable("检查已取消"))
        }
        let rootPath = root.standardizedFileURL.path
        let groupPath = rootPath + "/" + groupDatabaseRelativePath

        var selectedPath: String?
        var selectedLabel: String?
        var pathInfo = stat()
        if lstat(groupPath, &pathInfo) == 0 {
            selectedPath = groupPath
            selectedLabel = groupDatabaseRelativePath
        } else {
            let groupCode = errno
            if groupCode != ENOENT && groupCode != ENOTDIR {
                if groupCode == EACCES || groupCode == EPERM {
                    return Report(state: .unavailable("数据库路径没有读取权限"))
                }
                return Report(state: .unavailable("无法读取数据库路径信息"))
            }
            if let alternateDatabasePath {
                let alternatePath = alternateDatabasePath.standardizedFileURL.path
                if lstat(alternatePath, &pathInfo) == 0 {
                    selectedPath = alternatePath
                    selectedLabel = alternateDatabaseLabel
                } else {
                    let altCode = errno
                    if altCode == ENOENT || altCode == ENOTDIR {
                        return Report(state: .databaseMissing, databasePath: groupDatabaseRelativePath)
                    }
                    if altCode == EACCES || altCode == EPERM {
                        return Report(state: .unavailable("数据库路径没有读取权限"), databasePath: alternateDatabaseLabel)
                    }
                    return Report(state: .unavailable("无法读取数据库路径信息"), databasePath: alternateDatabaseLabel)
                }
            } else {
                return Report(state: .databaseMissing)
            }
        }
        guard let selectedPath, let selectedLabel else {
            return Report(state: .databaseMissing)
        }
        guard pathInfo.st_mode & S_IFMT == S_IFREG else {
            return Report(state: .unavailable("数据库路径是符号链接或非普通文件，未跟随"), databasePath: selectedLabel)
        }
        let databaseBytes = UInt64(max(0, pathInfo.st_size))
        let probeFD = selectedPath.withCString {
            Darwin.open($0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        }
        guard probeFD >= 0 else {
            let code = errno
            if code == ENOENT { return Report(state: .databaseMissing, databasePath: selectedLabel) }
            if code == EACCES || code == EPERM {
                return Report(state: .unavailable("数据库没有读取权限"), databasePath: selectedLabel)
            }
            return Report(state: .unavailable("数据库无法读取"), databasePath: selectedLabel)
        }
        close(probeFD)

        let budget = max(deadlineSeconds, 0)
        let deadline = ProcessInfo.processInfo.systemUptime + budget
        guard deadline > ProcessInfo.processInfo.systemUptime else {
            return Report(state: .unavailable("检查时间预算已耗尽"), databasePath: selectedLabel)
        }

        let result: BoundedReadCommand.Result
        do {
            result = try await runner(
                URL(fileURLWithPath: "/usr/bin/sqlite3"),
                ["-readonly", selectedPath, query],
                2,
                maxOutputBytes,
                []
            )
        } catch is CancellationError {
            return Report(state: .unavailable("检查已取消"), databasePath: selectedLabel)
        } catch CLIError.timeout {
            return Report(state: .unavailable("检查超时"), databasePath: selectedLabel)
        } catch CLIError.tooLarge {
            return Report(state: .unavailable("返回结果超出上限"), databasePath: selectedLabel)
        } catch {
            return Report(state: .unavailable("sqlite3 或数据库不可用"), databasePath: selectedLabel)
        }

        if Task.isCancelled {
            return Report(state: .unavailable("检查已取消"), databasePath: selectedLabel)
        }
        guard result.status == 0, result.stderr.isEmpty else {
            return Report(state: .unavailable("数据库读取失败"), databasePath: selectedLabel)
        }
        guard let text = String(data: result.stdout, encoding: .utf8) else {
            return Report(state: .unavailable("返回结果无法识别"), databasePath: selectedLabel)
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.allSatisfy({ $0.isASCII && $0.isNumber }),
              let count = Int(trimmed) else {
            return Report(state: .unavailable("返回结果无法识别"), databasePath: selectedLabel)
        }
        return Report(
            state: .available(
                databaseBytes: databaseBytes,
                oldRecordCount: count,
                overSizeThreshold: databaseBytes >= sizeThresholdBytes
            ),
            databasePath: selectedLabel
        )
    }

    /// 旧版系统使用的 `DARWIN_USER_DIR/com.apple.notificationcenter/db2/db`；
    /// 仅在首选 group container 路径缺失时作为回退读取。
    private static func notificationCenterDarwinPath() -> URL? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let length = confstr(_CS_DARWIN_USER_DIR, &buffer, buffer.count)
        guard length > 0 else { return nil }
        let dir = String(cString: buffer)
        guard !dir.isEmpty else { return nil }
        return URL(fileURLWithPath: dir).appendingPathComponent("com.apple.notificationcenter/db2/db")
    }
}

// MARK: - F156 邮件、信息与 Safari 数据库可压缩空间只读盘点

/// F156 · 邮件、信息与 Safari SQLite 数据库可压缩空间只读盘点。
///
/// 参考上游 `opt_sqlite_vacuum` 固定路径与阈值：
/// - Mail：`Library/Mail/V*/MailData/Envelope Index*`（排除 `-wal` / `-shm`）；
/// - Messages：`Library/Messages/chat.db`；
/// - Safari：`Library/Safari/History.db`、`Library/Safari/TopSites.db`；
/// - 只读解析 SQLite 文件头部（魔数、页大小、页数、freelist 页数）估算空闲字节，
///   大于 100 MB 的数据库按上游策略跳过并标注，小于 5% freelist 视为已紧凑；
/// - 不执行 VACUUM、不打开写事务、不修改数据库文件，也不检查 Mail/Safari/Messages
///   是否正在运行或校验 integrity_check；只列候选供复核。
public enum DatabaseVacuumAudit {
    public enum DatabaseState: Equatable, Sendable {
        case healthy
        case vacuumCandidate
        case tooLarge
        case notSQLite
        case unreadable(String)

        public var label: String {
            switch self {
            case .healthy: return "已较紧凑"
            case .vacuumCandidate: return "可复核候选"
            case .tooLarge: return "超过 100 MB 上限，按上游策略跳过"
            case .notSQLite: return "不是可识别的 SQLite 数据库"
            case .unreadable(let reason): return "无法读取：\(reason)"
            }
        }
    }

    public struct Entry: Identifiable, Equatable, Sendable {
        /// home 相对路径，稳定唯一。
        public let id: String
        public let label: String
        public let path: String
        public let fileBytes: UInt64
        public let pageCount: UInt32
        public let freelistCount: UInt32
        public let freeBytes: UInt64
        public let state: DatabaseState

        public init(
            id: String,
            label: String,
            path: String,
            fileBytes: UInt64,
            pageCount: UInt32,
            freelistCount: UInt32,
            freeBytes: UInt64,
            state: DatabaseState
        ) {
            self.id = id
            self.label = label
            self.path = path
            self.fileBytes = fileBytes
            self.pageCount = pageCount
            self.freelistCount = freelistCount
            self.freeBytes = freeBytes
            self.state = state
        }
    }

    public struct Report: Equatable, Sendable {
        public let entries: [Entry]
        public let incomplete: [String]

        public init(entries: [Entry], incomplete: [String]) {
            self.entries = entries
            self.incomplete = incomplete
        }
    }

    public static let maxDatabaseBytes: UInt64 = 100 * 1024 * 1024
    public static let note = "只读解析 Mail、Messages 与 Safari 数据库头部的页数与空闲页统计；不执行 VACUUM、不写入数据库、不关闭或重启应用，未检查应用是否正在运行。"

    private static let mailRootComponents = ["Library", "Mail"]
    private static let maxHeaderBytes = 100

    /// 生产入口：只读盘点当前用户 home 下的固定数据库。
    public static func local(deadlineSeconds: Double = 3) -> Report {
        scan(root: FileManager.default.homeDirectoryForCurrentUser, deadlineSeconds: deadlineSeconds)
    }

    /// 测试注入入口：root 由调用方提供，不访问真实 HOME 或数据库。
    static func scan(
        root: URL,
        deadlineSeconds: Double = 3,
        entryLimit: Int = 200
    ) -> Report {
        let budget = max(deadlineSeconds, 0)
        let deadline = ProcessInfo.processInfo.systemUptime + budget
        let rootPath = root.standardizedFileURL.path
        let clock = ProcessInfo.processInfo
        var remaining = max(entryLimit, 0)
        var entries: [Entry] = []
        var incomplete: [String] = []
        var stopped = false

        func appendNote(_ note: String) {
            guard incomplete.count < 32, !incomplete.contains(note) else { return }
            incomplete.append(note)
        }

        func inspect(relative: String, label: String, parentComponents: [String], fileName: String) {
            let relativePath = relative
            switch OptPath.openDirectory(root: rootPath, components: parentComponents) {
            case .missing:
                return
            case .notRealDirectory:
                appendNote("跳过符号链接或非目录：\(parentComponents.joined(separator: "/"))")
                return
            case .unreadable:
                appendNote("无法读取目录：\(parentComponents.joined(separator: "/"))")
                return
            case .opened(let parentFD):
                defer { close(parentFD) }
                var entryInfo = stat()
                let statResult = fileName.withCString {
                    fstatat(parentFD, $0, &entryInfo, AT_SYMLINK_NOFOLLOW)
                }
                guard statResult == 0 else { return }
                if entryInfo.st_mode & S_IFMT == S_IFLNK {
                    appendNote("跳过符号链接：\(relativePath)")
                    return
                }
                guard entryInfo.st_mode & S_IFMT == S_IFREG else { return }
                let fileBytes = UInt64(max(0, entryInfo.st_size))
                if fileBytes > maxDatabaseBytes {
                    entries.append(Entry(
                        id: relativePath, label: label, path: relativePath,
                        fileBytes: fileBytes, pageCount: 0, freelistCount: 0, freeBytes: 0,
                        state: .tooLarge
                    ))
                    return
                }
                let fileFD = fileName.withCString {
                    openat(parentFD, $0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
                }
                guard fileFD >= 0 else {
                    let code = errno
                    if code == ENOENT { return }
                    appendNote("无法读取数据库：\(relativePath)")
                    entries.append(Entry(
                        id: relativePath, label: label, path: relativePath,
                        fileBytes: fileBytes, pageCount: 0, freelistCount: 0, freeBytes: 0,
                        state: .unreadable("无法读取")
                    ))
                    return
                }
                defer { close(fileFD) }
                guard let header = optReadBounded(fd: fileFD, cap: maxHeaderBytes),
                      header.count >= maxHeaderBytes else {
                    entries.append(Entry(
                        id: relativePath, label: label, path: relativePath,
                        fileBytes: fileBytes, pageCount: 0, freelistCount: 0, freeBytes: 0,
                        state: .notSQLite
                    ))
                    return
                }
                let magic: [UInt8] = [
                    0x53, 0x51, 0x4C, 0x69, 0x74, 0x65, 0x20, 0x66,
                    0x6F, 0x72, 0x6D, 0x61, 0x74, 0x20, 0x33, 0x00
                ]
                guard Array(header.prefix(16)) == magic else {
                    entries.append(Entry(
                        id: relativePath, label: label, path: relativePath,
                        fileBytes: fileBytes, pageCount: 0, freelistCount: 0, freeBytes: 0,
                        state: .notSQLite
                    ))
                    return
                }
                let bytes = [UInt8](header)
                let rawPageSize = (UInt16(bytes[16]) << 8) | UInt16(bytes[17])
                let pageSize = rawPageSize == 1 ? 65536 : Int(rawPageSize)
                let pageCount = UInt32(bytes[28]) << 24 | UInt32(bytes[29]) << 16
                    | UInt32(bytes[30]) << 8 | UInt32(bytes[31])
                let freelistCount = UInt32(bytes[32]) << 24 | UInt32(bytes[33]) << 16
                    | UInt32(bytes[34]) << 8 | UInt32(bytes[35])
                guard pageSize >= 512, pageSize <= 65536, pageSize & (pageSize - 1) == 0,
                      pageCount > 0, freelistCount <= pageCount else {
                    entries.append(Entry(
                        id: relativePath, label: label, path: relativePath,
                        fileBytes: fileBytes, pageCount: pageCount, freelistCount: freelistCount, freeBytes: 0,
                        state: .notSQLite
                    ))
                    return
                }
                let freeBytes = UInt64(freelistCount) * UInt64(pageSize)
                let isHealthy = UInt64(freelistCount) * 100 < UInt64(pageCount) * 5
                entries.append(Entry(
                    id: relativePath, label: label, path: relativePath,
                    fileBytes: fileBytes, pageCount: pageCount, freelistCount: freelistCount,
                    freeBytes: freeBytes,
                    state: isHealthy ? .healthy : .vacuumCandidate
                ))
            }
        }

        func consumeEntryBudget() -> Bool {
            if clock.systemUptime >= deadline {
                appendNote("超过时间预算（\(Int(budget)) 秒），已停止检查")
                stopped = true
                return false
            }
            if remaining <= 0 {
                appendNote("达到条目上限（\(max(entryLimit, 0))），结果不完整")
                stopped = true
                return false
            }
            remaining -= 1
            return true
        }

        // 1) Mail：直接子目录 V* / MailData / Envelope Index*
        if !stopped, clock.systemUptime >= deadline {
            appendNote("超过时间预算（\(Int(budget)) 秒），已停止检查")
            stopped = true
        }
        if !stopped {
            switch OptPath.openDirectory(root: rootPath, components: mailRootComponents) {
            case .missing:
                break
            case .notRealDirectory:
                appendNote("跳过符号链接或非目录：\(mailRootComponents.joined(separator: "/"))")
            case .unreadable:
                appendNote("无法读取目录：\(mailRootComponents.joined(separator: "/"))")
            case .opened(let mailFD):
                if let stream = fdopendir(mailFD) {
                    let streamFD = Darwin.dirfd(stream)
                    var mailDirs: [String] = []
                    while true {
                        if clock.systemUptime >= deadline {
                            appendNote("超过时间预算（\(Int(budget)) 秒），已停止检查")
                            stopped = true
                            break
                        }
                        errno = 0
                        guard let entry = readdir(stream) else {
                            if errno != 0 { appendNote("读取目录失败：Library/Mail") }
                            break
                        }
                        let name = OptPath.entryName(entry)
                        if name == "." || name == ".." { continue }
                        guard name.hasPrefix("V") else { continue }
                        var info = stat()
                        let statResult = name.withCString { fstatat(streamFD, $0, &info, AT_SYMLINK_NOFOLLOW) }
                        guard statResult == 0, info.st_mode & S_IFMT == S_IFDIR else { continue }
                        mailDirs.append(name)
                    }
                    closedir(stream)
                    for mailDir in mailDirs.sorted() {
                        if stopped { break }
                        let mailDataComponents = mailRootComponents + [mailDir, "MailData"]
                        switch OptPath.openDirectory(root: rootPath, components: mailDataComponents) {
                        case .missing:
                            continue
                        case .notRealDirectory:
                            appendNote("跳过符号链接或非目录：\(mailDataComponents.joined(separator: "/"))")
                            continue
                        case .unreadable:
                            appendNote("无法读取目录：\(mailDataComponents.joined(separator: "/"))")
                            continue
                        case .opened(let dataFD):
                            var candidates: [String] = []
                            if let dataStream = fdopendir(dataFD) {
                                let dataStreamFD = Darwin.dirfd(dataStream)
                                while true {
                                    if clock.systemUptime >= deadline {
                                        appendNote("超过时间预算（\(Int(budget)) 秒），已停止检查")
                                        stopped = true
                                        break
                                    }
                                    errno = 0
                                    guard let entry = readdir(dataStream) else {
                                        if errno != 0 {
                                            appendNote("读取目录失败：\(mailDataComponents.joined(separator: "/"))")
                                        }
                                        break
                                    }
                                    let name = OptPath.entryName(entry)
                                    if name == "." || name == ".." { continue }
                                    guard name.hasPrefix("Envelope Index"),
                                          !name.hasSuffix("-wal"),
                                          !name.hasSuffix("-shm") else { continue }
                                    var info = stat()
                                    let statResult = name.withCString {
                                        fstatat(dataStreamFD, $0, &info, AT_SYMLINK_NOFOLLOW)
                                    }
                                    guard statResult == 0 else { continue }
                                    if info.st_mode & S_IFMT == S_IFREG || info.st_mode & S_IFMT == S_IFLNK {
                                        candidates.append(name)
                                    }
                                }
                                closedir(dataStream)
                            } else {
                                close(dataFD)
                            }
                            for name in candidates.sorted() {
                                if stopped { break }
                                guard consumeEntryBudget() else { break }
                                let relative = mailDataComponents.joined(separator: "/") + "/" + name
                                inspect(
                                    relative: relative,
                                    label: "邮件数据库",
                                    parentComponents: mailDataComponents,
                                    fileName: name
                                )
                            }
                        }
                    }
                } else {
                    close(mailFD)
                    appendNote("无法读取目录：Library/Mail")
                }
            }
        }

        // 2) 固定文件：Messages 与 Safari。
        let fixed: [(label: String, relative: String, parent: [String], file: String)] = [
            ("信息数据库", "Library/Messages/chat.db", ["Library", "Messages"], "chat.db"),
            ("Safari 历史数据库", "Library/Safari/History.db", ["Library", "Safari"], "History.db"),
            ("Safari 常用网站数据库", "Library/Safari/TopSites.db", ["Library", "Safari"], "TopSites.db")
        ]
        for item in fixed {
            if stopped { break }
            guard consumeEntryBudget() else { break }
            inspect(relative: item.relative, label: item.label, parentComponents: item.parent, fileName: item.file)
        }

        return Report(entries: entries, incomplete: incomplete)
    }
}

// MARK: - 共享只读文件辅助

private enum OptPath {
    enum DirectoryOpen {
        case missing
        case notRealDirectory(String)
        case unreadable(String)
        case opened(Int32)
    }

    /// 从 root 起逐级 `O_NOFOLLOW` 打开真实目录；返回的 fd 由调用方关闭。
    static func openDirectory(root: String, components: [String]) -> DirectoryOpen {
        guard root.hasPrefix("/"), !root.utf8.contains(0) else { return .unreadable("根目录") }
        let rootFD = root.withCString {
            Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        }
        guard rootFD >= 0 else {
            let code = errno
            switch code {
            case ENOENT: return .missing
            case ELOOP, ENOTDIR: return .notRealDirectory("根目录")
            default: return .unreadable("根目录")
            }
        }
        var current = rootFD
        var relative = ""
        for component in components {
            relative += (relative.isEmpty ? "" : "/") + component
            var info = stat()
            let status = component.withCString { fstatat(current, $0, &info, AT_SYMLINK_NOFOLLOW) }
            if status != 0 {
                let code = errno
                close(current)
                if code == ENOENT { return .missing }
                if code == ENOTDIR { return .notRealDirectory(relative) }
                return .unreadable(relative)
            }
            guard info.st_mode & S_IFMT == S_IFDIR else {
                close(current)
                return .notRealDirectory(relative)
            }
            let next = component.withCString {
                openat(current, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            }
            close(current)
            guard next >= 0 else {
                let code = errno
                if code == ENOENT { return .missing }
                if code == ELOOP || code == ENOTDIR { return .notRealDirectory(relative) }
                return .unreadable(relative)
            }
            current = next
        }
        return .opened(current)
    }

    static func entryName(_ entry: UnsafeMutablePointer<dirent>) -> String {
        withUnsafePointer(to: &entry.pointee.d_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<dirent>.size) {
                String(cString: $0)
            }
        }
    }
}

private enum OptFileReadOutcome {
    case missing
    case notRealDirectory
    case unreadable
    case tooLarge
    case data(Data)
}

private func optReadFile(rootPath: String, relative: String, maxBytes: Int) -> OptFileReadOutcome {
    let components = relative.split(separator: "/").map(String.init)
    guard let fileName = components.last else { return .missing }
    let parent = Array(components.dropLast())
    let parentFD: Int32
    switch OptPath.openDirectory(root: rootPath, components: parent) {
    case .missing:
        return .missing
    case .notRealDirectory:
        return .notRealDirectory
    case .unreadable:
        return .unreadable
    case .opened(let fd):
        parentFD = fd
    }
    defer { close(parentFD) }
    let fileFD = fileName.withCString {
        openat(parentFD, $0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    }
    guard fileFD >= 0 else {
        let code = errno
        if code == ENOENT { return .missing }
        if code == ELOOP { return .notRealDirectory }
        return .unreadable
    }
    defer { close(fileFD) }
    var info = stat()
    guard fstat(fileFD, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
        return .unreadable
    }
    guard info.st_size <= Int64(maxBytes) else { return .tooLarge }
    guard let data = optReadBounded(fd: fileFD, cap: maxBytes) else { return .unreadable }
    return .data(data)
}

private func optReadBounded(fd: Int32, cap: Int) -> Data? {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
        let count = Darwin.read(fd, &buffer, buffer.count)
        if count < 0 {
            if errno == EINTR { continue }
            return nil
        }
        if count == 0 { return data }
        guard data.count + count <= cap else { return nil }
        data.append(buffer, count: count)
    }
}

/// 只读读取 `.app` 包的 CFBundleIdentifier；不跟随任何符号链接，不读其他内容。
private func optReadBundleIdentifier(at path: String) -> String? {
    guard path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
    var pathInfo = stat()
    guard lstat(path, &pathInfo) == 0, pathInfo.st_mode & S_IFMT == S_IFDIR else { return nil }
    let rootFD = path.withCString {
        Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    }
    guard rootFD >= 0 else { return nil }
    defer { close(rootFD) }
    let contentsFD = "Contents".withCString {
        openat(rootFD, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    }
    guard contentsFD >= 0 else { return nil }
    defer { close(contentsFD) }
    let plistFD = "Info.plist".withCString {
        openat(contentsFD, $0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    }
    guard plistFD >= 0 else { return nil }
    defer { close(plistFD) }
    var plistInfo = stat()
    guard fstat(plistFD, &plistInfo) == 0,
          plistInfo.st_mode & S_IFMT == S_IFREG,
          plistInfo.st_size <= Int64(256 * 1024),
          let data = optReadBounded(fd: plistFD, cap: 256 * 1024) else {
        return nil
    }
    guard let parsed = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
          let dictionary = parsed as? [String: Any],
          let identifier = (dictionary["CFBundleIdentifier"] as? String)?
              .trimmingCharacters(in: .whitespacesAndNewlines),
          !identifier.isEmpty,
          identifier.lowercased() != "unknown" else {
        return nil
    }
    return identifier
}
