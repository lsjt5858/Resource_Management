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

    private static func collectInstalledBundleIDs(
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
