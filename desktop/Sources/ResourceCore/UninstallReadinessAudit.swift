import Darwin
import Foundation

// MARK: - 卸载只读审查共用类型

/// 应用审查对象：仅依赖清单中已解码的字段，不读取清单以外的信息。
public struct UninstallAuditSubject: Equatable, Sendable {
    public let name: String
    public let path: String
    public let bundleID: String?
    public let source: String?
    public let uninstallName: String?
    public let sourceInvalid: Bool

    public init(
        name: String,
        path: String,
        bundleID: String? = nil,
        source: String? = nil,
        uninstallName: String? = nil,
        sourceInvalid: Bool = false
    ) {
        self.name = name
        self.path = path
        self.bundleID = bundleID
        self.source = source
        self.uninstallName = uninstallName
        self.sourceInvalid = sourceInvalid
    }

    public init(_ app: InstalledApp) {
        let normalizedBundle = Self.validIdentifier(app.bundle_id.text)
        name = app.name
        path = app.path
        bundleID = normalizedBundle
        source = app.source.text?.trimmingCharacters(in: .whitespacesAndNewlines)
        uninstallName = app.uninstall_name.text?.trimmingCharacters(in: .whitespacesAndNewlines)
        sourceInvalid = app.source.isInvalid
    }

    /// 有效 Bundle ID：去除首尾空白，拒绝空值、`unknown`、路径分隔符与控制字符。
    static func validIdentifier(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.lowercased() != "unknown",
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.unicodeScalars.contains(where: { $0.value == 0 || $0.value < 0x20 })
        else { return nil }
        return trimmed
    }

    /// 仅用于固定目录下的直接名称匹配，拒绝 `.`、`..` 与路径分隔符。
    static func validEntryBaseName(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed != ".",
              trimmed != "..",
              trimmed.lowercased() != "unknown",
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.unicodeScalars.contains(where: { $0.value == 0 || $0.value < 0x20 })
        else { return nil }
        return trimmed
    }
}

// MARK: - F021 残留证据审查

/// F021 · 卸载残留证据只读审查。
///
/// 只对 home 下固定用户目录的直接子项做**精确名称**匹配：
/// - Bundle ID 完全相等 → 自动匹配（`.bundleIDExact`）；
/// - 应用名称完全相等 → 仅作需确认线索（`.nameOnly`）；
/// - 不按前缀、子串、大小写折叠或模糊名称匹配，绝不把相似名称当作归属；
/// - 只读取目录元数据与条目名称，不读文件内容，不计算大小，不删除、不移动；
/// - 符号链接条目只在名称本来会匹配时跳过并记录，不跟随；目录根为符号链接时不扫描；
/// - 受条目上限、候选数量上限与整体时间预算约束。
public enum AppRemnantAudit {
    public enum Confidence: Equatable, Sendable {
        case bundleIDExact
        case nameOnly
    }

    public struct Finding: Identifiable, Equatable, Sendable {
        /// home 相对路径（如 `Library/Caches/com.example.app`），稳定唯一。
        public let id: String
        /// 固定类别标签。
        public let category: String
        /// home 相对路径；不包含宿主绝对 home。
        public let path: String
        public let confidence: Confidence
        public let isDirectory: Bool
        /// 只读估算大小；目录遍历超过预算、条目上限或读取失败时为 nil。
        public let measuredBytes: UInt64?

        public init(
            id: String,
            category: String,
            path: String,
            confidence: Confidence,
            isDirectory: Bool,
            measuredBytes: UInt64? = nil
        ) {
            self.id = id
            self.category = category
            self.path = path
            self.confidence = confidence
            self.isDirectory = isDirectory
            self.measuredBytes = measuredBytes
        }

        /// 展示路径；临时缓存使用虚拟前缀，展示时还原为用户临时缓存目录。
        public var displayPath: String {
            if path.hasPrefix(AppRemnantAudit.tempCachePrefix) {
                let base = AppRemnantAudit.darwinUserCacheDirectory()?.path ?? NSTemporaryDirectory()
                return base + "/" + path.dropFirst(AppRemnantAudit.tempCachePrefix.count)
            }
            if path.hasPrefix(AppRemnantAudit.tempDirectoryPrefix) {
                return NSTemporaryDirectory() + path.dropFirst(AppRemnantAudit.tempDirectoryPrefix.count)
            }
            if path.hasPrefix("/") { return path }
            return "~/" + path
        }

        /// 归属线索说明；固定文案，不包含额外私人信息。
        public var clue: String {
            switch confidence {
            case .bundleIDExact: "Bundle ID 精确匹配"
            case .nameOnly: "名称精确匹配（需确认）"
            }
        }
    }

    public struct Report: Equatable, Sendable {
        public let appName: String
        public let bundleID: String?
        public let findings: [Finding]
        /// 实际打开并检查的类别标签，按固定类别顺序。
        public let checkedCategories: [String]
        public let incomplete: [String]

        public init(
            appName: String,
            bundleID: String?,
            findings: [Finding],
            checkedCategories: [String],
            incomplete: [String]
        ) {
            self.appName = appName
            self.bundleID = bundleID
            self.findings = findings
            self.checkedCategories = checkedCategories
            self.incomplete = incomplete
        }

        public var autoMatches: [Finding] { findings.filter { $0.confidence == .bundleIDExact } }
        public var needsConfirmation: [Finding] { findings.filter { $0.confidence == .nameOnly } }
    }

    private struct Category {
        let label: String
        let components: [String]
        let suffix: String
        let allowsNameMatch: Bool

        var relativePath: String { components.joined(separator: "/") }
    }

    private static let categories: [Category] = [
        Category(label: "应用支持", components: ["Library", "Application Support"], suffix: "", allowsNameMatch: true),
        Category(label: "缓存", components: ["Library", "Caches"], suffix: "", allowsNameMatch: true),
        Category(label: "偏好设置", components: ["Library", "Preferences"], suffix: ".plist", allowsNameMatch: true),
        Category(label: "日志", components: ["Library", "Logs"], suffix: "", allowsNameMatch: true),
        Category(label: "窗口状态", components: ["Library", "Saved Application State"], suffix: ".savedState", allowsNameMatch: true),
        Category(label: "沙盒容器", components: ["Library", "Containers"], suffix: "", allowsNameMatch: false),
        Category(label: "HTTP 存储", components: ["Library", "HTTPStorages"], suffix: "", allowsNameMatch: false),
        Category(label: "WebKit 数据", components: ["Library", "WebKit"], suffix: "", allowsNameMatch: false)
    ]

    private static let maxFindings = 64
    private static let maxIncompleteNotes = 32

    public static let tempCachePrefix = "@DarwinUserCache/"
    public static let tempDirectoryPrefix = "@DarwinUserTemp/"

    public static func darwinUserCacheDirectory() -> URL? {
        URL(fileURLWithPath: NSTemporaryDirectory()).deletingLastPathComponent().appendingPathComponent("C", isDirectory: true)
    }

    /// 生产入口：只读检查当前用户 home 下的固定目录。
    public static func local(
        name: String,
        bundleID: String?,
        deadlineSeconds: Double = 3
    ) -> Report {
        scan(
            root: FileManager.default.homeDirectoryForCurrentUser,
            appName: name,
            bundleID: bundleID,
            deadlineSeconds: deadlineSeconds
        )
    }

    /// 生产入口：带应用包完整身份（主/helper Bundle ID、CFBundleName/可执行名）。
    public static func local(app: InstalledApp, deadlineSeconds: Double = 3) -> Report {
        let subject = UninstallAuditSubject(app)
        let identity = AppBundleIdentity.read(appPath: app.path, fallbackName: app.name, fallbackBundleID: subject.bundleID)
        return scan(
            root: FileManager.default.homeDirectoryForCurrentUser,
            appName: app.name,
            bundleID: subject.bundleID,
            identity: identity,
            deadlineSeconds: deadlineSeconds,
            includeTemporary: true
        )
    }

    /// 测试注入入口：root 由调用方提供，不访问真实 HOME。
    static func scan(
        root: URL,
        appName: String,
        bundleID: String?,
        deadlineSeconds: Double = 3,
        entryLimit: Int = 2000
    ) -> Report {
        scan(root: root, appName: appName, bundleID: bundleID, identity: nil,
             deadlineSeconds: deadlineSeconds, entryLimit: entryLimit, includeTemporary: false)
    }

    static func scan(
        root: URL,
        appName: String,
        bundleID: String?,
        identity: AppBundleIdentity?,
        deadlineSeconds: Double = 3,
        entryLimit: Int = 2000,
        includeTemporary: Bool = false
    ) -> Report {
        let validBundle = UninstallAuditSubject.validIdentifier(bundleID)
        let validName = UninstallAuditSubject.validEntryBaseName(appName)
        let displayName = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let rootPath = root.standardizedFileURL.path
        let bundleIDSet = Set(([validBundle].compactMap { $0 } + (identity?.bundleIDs ?? [])))
        let nameSet = Set(([validName].compactMap { $0 } + (identity?.names ?? [])))
        let diagnosticNames = Array(Set((identity?.diagnosticNames ?? []) + [validName].compactMap { $0 }))

        guard !bundleIDSet.isEmpty || !nameSet.isEmpty else {
            return Report(
                appName: displayName,
                bundleID: validBundle,
                findings: [],
                checkedCategories: [],
                incomplete: ["应用名称或 Bundle ID 无效，未检查残留证据"]
            )
        }

        let budget = max(deadlineSeconds, 0)
        let deadline = ProcessInfo.processInfo.systemUptime + budget
        let limit = max(entryLimit, 0)
        var remaining = limit
        var findings: [(order: Int, finding: Finding)] = []
        var checkedCategories: [String] = []
        var incomplete: [String] = []
        var stopped = false

        func appendNote(_ note: String) {
            guard incomplete.count < maxIncompleteNotes, !incomplete.contains(note) else { return }
            incomplete.append(note)
        }

        for (order, category) in categories.enumerated() {
            if stopped { break }
            if ProcessInfo.processInfo.systemUptime >= deadline {
                appendNote("超过时间预算（\(Int(budget)) 秒），已停止检查")
                break
            }
            switch UninstallPath.openDirectory(root: rootPath, components: category.components) {
            case .missing:
                continue
            case .notRealDirectory(let relative):
                appendNote("跳过符号链接或非目录：\(relative)")
                continue
            case .unreadable(let relative):
                appendNote("无法读取目录：\(relative)")
                continue
            case .opened(let fd):
                guard let stream = fdopendir(fd) else {
                    close(fd)
                    appendNote("无法读取目录：\(category.relativePath)")
                    continue
                }
                checkedCategories.append(category.label)
                let streamFD = Darwin.dirfd(stream)
                defer { closedir(stream) }

                while true {
                    if ProcessInfo.processInfo.systemUptime >= deadline {
                        appendNote("超过时间预算（\(Int(budget)) 秒），已停止检查")
                        stopped = true
                        break
                    }
                    errno = 0
                    guard let entry = readdir(stream) else {
                        if errno != 0 { appendNote("读取目录失败：\(category.relativePath)") }
                        break
                    }
                    let name = UninstallPath.entryName(entry)
                    if name == "." || name == ".." { continue }
                    if remaining <= 0 {
                        appendNote("达到条目上限（\(limit)），已停止检查")
                        stopped = true
                        break
                    }
                    remaining -= 1

                    let relativePath = category.relativePath + "/" + name
                    let confidence: Confidence
                    let baseName = category.suffix.isEmpty ? name : String(name.dropLast(category.suffix.count))
                    if category.suffix.isEmpty || name.hasSuffix(category.suffix) {
                        if bundleIDSet.contains(baseName) {
                            confidence = .bundleIDExact
                        } else if category.allowsNameMatch, nameSet.contains(baseName) {
                            confidence = .nameOnly
                        } else {
                            continue
                        }
                    } else {
                        continue
                    }

                    var status = stat()
                    let statResult = name.withCString { fstatat(streamFD, $0, &status, AT_SYMLINK_NOFOLLOW) }
                    guard statResult == 0 else {
                        appendNote("无法读取条目元数据：\(relativePath)")
                        continue
                    }
                    let type = status.st_mode & S_IFMT
                    if type == S_IFLNK {
                        appendNote("跳过符号链接：\(relativePath)")
                        continue
                    }
                    guard type == S_IFDIR || type == S_IFREG else {
                        appendNote("跳过非常规文件：\(relativePath)")
                        continue
                    }
                    guard findings.count < maxFindings else {
                        appendNote("候选数量超过上限（\(maxFindings)），部分候选未列出")
                        stopped = true
                        break
                    }
                    let measured = measureBytes(path: root.appendingPathComponent(relativePath),
                                                isDirectory: type == S_IFDIR,
                                                statSize: status.st_size, deadline: deadline)
                    findings.append((
                        order: order,
                        finding: Finding(
                            id: relativePath,
                            category: category.label,
                            path: relativePath,
                            confidence: confidence,
                            isDirectory: type == S_IFDIR,
                            measuredBytes: measured
                        )
                    ))
                }
            }
        }

        // 诊断报告：Library/Logs/DiagnosticReports 下按应用/helper 名称前缀匹配。
        if !stopped, ProcessInfo.processInfo.systemUptime < deadline, !diagnosticNames.isEmpty,
           case .opened(let fd) = UninstallPath.openDirectory(root: rootPath, components: ["Library", "Logs", "DiagnosticReports"]) {
            defer { close(fd) }
            checkedCategories.append("诊断报告")
            let directory = root.appendingPathComponent("Library/Logs/DiagnosticReports")
            if let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) {
                for name in names.sorted() {
                    if ProcessInfo.processInfo.systemUptime >= deadline {
                        appendNote("超过时间预算（\(Int(budget)) 秒），已停止检查")
                        stopped = true
                        break
                    }
                    guard matchesDiagnosticPrefix(name, names: diagnosticNames) else { continue }
                    let url = directory.appendingPathComponent(name)
                    var status = stat()
                    let result = name.withCString { fstatat(fd, $0, &status, AT_SYMLINK_NOFOLLOW) }
                    guard result == 0 else { continue }
                    let type = status.st_mode & S_IFMT
                    guard type == S_IFDIR || type == S_IFREG else {
                        if type == S_IFLNK { appendNote("跳过符号链接：Library/Logs/DiagnosticReports/\(name)") }
                        continue
                    }
                    guard findings.count < maxFindings else {
                        appendNote("候选数量超过上限（\(maxFindings)），部分候选未列出")
                        stopped = true
                        break
                    }
                    let relativePath = "Library/Logs/DiagnosticReports/" + name
                    findings.append((order: categories.count + 1, finding: Finding(
                        id: relativePath,
                        category: "系统崩溃报告",
                        path: relativePath,
                        confidence: .nameOnly,
                        isDirectory: type == S_IFDIR,
                        measuredBytes: measureBytes(path: url, isDirectory: type == S_IFDIR,
                                                    statSize: status.st_size, deadline: deadline)
                    )))
                }
            }
        }

        // 用户级临时缓存（/private/var/folders/.../C）与临时目录（.../T）：
        // 只匹配已收集的精确 Bundle ID 或其子标识（helper/accessory）。
        if includeTemporary, !stopped, ProcessInfo.processInfo.systemUptime < deadline, !bundleIDSet.isEmpty {
            let roots: [(String, URL, String)] = [
                (tempCacheDirectoryPrefix, darwinUserCacheDirectory() ?? URL(fileURLWithPath: "/nonexistent"), "临时缓存"),
                (tempDirectoryPrefix, URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true), "临时文件")
            ]
            for (prefix, rootURL, label) in roots {
                guard ProcessInfo.processInfo.systemUptime < deadline,
                      let entries = try? FileManager.default.contentsOfDirectory(atPath: rootURL.path) else { continue }
                checkedCategories.append(label)
                for name in entries.sorted() {
                    if ProcessInfo.processInfo.systemUptime >= deadline {
                        appendNote("超过时间预算（\(Int(budget)) 秒），已停止检查")
                        stopped = true
                        break
                    }
                    guard matchesBundleFamily(name, bundleIDs: bundleIDSet) else { continue }
                    guard findings.count < maxFindings else {
                        appendNote("候选数量超过上限（\(maxFindings)），部分候选未列出")
                        stopped = true
                        break
                    }
                    let url = rootURL.appendingPathComponent(name)
                    let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    guard values?.isSymbolicLink != true, values?.isDirectory != nil else {
                        appendNote("跳过符号链接或非常规文件：\(prefix)\(name)")
                        continue
                    }
                    let isDirectory = values?.isDirectory == true
                    findings.append((order: categories.count + 2, finding: Finding(
                        id: prefix + name,
                        category: label,
                        path: prefix + name,
                        confidence: .bundleIDExact,
                        isDirectory: isDirectory,
                        measuredBytes: measureBytes(path: url, isDirectory: isDirectory,
                                                    statSize: 0, deadline: deadline)
                    )))
                }
            }
        }

        let sorted = findings.sorted { lhs, rhs in
            if lhs.order != rhs.order { return lhs.order < rhs.order }
            return lhs.finding.path < rhs.finding.path
        }.map(\.finding)

        return Report(
            appName: displayName,
            bundleID: validBundle,
            findings: sorted,
            checkedCategories: checkedCategories,
            incomplete: incomplete
        )
    }

    static let tempCacheDirectoryPrefix = tempCachePrefix

    private static func matchesBundleFamily(_ entryName: String, bundleIDs: Set<String>) -> Bool {
        for id in bundleIDs {
            if entryName == id || entryName.hasPrefix(id + ".") { return true }
        }
        return false
    }

    private static func matchesDiagnosticPrefix(_ fileName: String, names: [String]) -> Bool {
        for name in names {
            guard fileName.hasPrefix(name) else { continue }
            if fileName.count == name.count { return true }
            let next = fileName[fileName.index(fileName.startIndex, offsetBy: name.count)]
            if next == " " || next == "(" || next == "-" || next == "_" || next == "." { return true }
        }
        return false
    }

    private static func measureBytes(path: URL, isDirectory: Bool, statSize: Int64, deadline: Double) -> UInt64? {
        if !isDirectory { return UInt64(max(0, statSize)) }
        let localDeadline = min(deadline, ProcessInfo.processInfo.systemUptime + 0.35)
        var total: UInt64 = 0
        var visited = 0
        guard let enumerator = FileManager.default.enumerator(
            at: path, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey],
            options: [], errorHandler: { _, _ in true }
        ) else { return nil }
        while let item = enumerator.nextObject() as? URL {
            visited += 1
            if visited > 2500 || ProcessInfo.processInfo.systemUptime >= localDeadline { return nil }
            guard let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]),
                  values.isSymbolicLink != true, values.isRegularFile == true,
                  let size = values.fileSize, size > 0 else { continue }
            total &+= UInt64(size)
        }
        return total
    }
}

// MARK: - F022 多副本与共享容器保护

/// F022 · 多副本与共享容器只读保护审查。
///
/// - 多副本：仅把**有效 Bundle ID 相同**且标准化后安装路径不同的清单条目归为多副本；
///   缺失 / `unknown` / 类型异常 Bundle ID 不作推断，名称相同不视为副本；
/// - 同 App 多份副本的结论固定为「只处理选中项，其他副本保留」，本版不执行任何移除；
/// - 共享容器：只读清点 `Library/Group Containers` 直属真实目录，按 Bundle ID 子串
///   标出「可能关联」的容器名称；不证明归属、不声称无其他 App 使用；
///   所有群组容器固定保留，不删除、不移除、不跟随符号链接；
/// - 受条目上限与整体时间预算约束。
public enum AppCopyProtectionAudit {
    public struct Copy: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let path: String

        public init(id: String, name: String, path: String) {
            self.id = id
            self.name = name
            self.path = path
        }
    }

    public struct DuplicateGroup: Identifiable, Equatable, Sendable {
        /// 有效 Bundle ID，稳定唯一。
        public let id: String
        public let bundleID: String
        public let copies: [Copy]

        public init(id: String, bundleID: String, copies: [Copy]) {
            self.id = id
            self.bundleID = bundleID
            self.copies = copies
        }
    }

    public struct SharedContainers: Equatable, Sendable {
        public let scanned: Bool
        public let total: Int
        /// 名称包含任一已检查应用 Bundle ID 的群组容器名；仅表示可能关联。
        public let possibleMatches: [String]

        public init(scanned: Bool, total: Int, possibleMatches: [String]) {
            self.scanned = scanned
            self.total = total
            self.possibleMatches = possibleMatches
        }
    }

    public struct Report: Equatable, Sendable {
        public let duplicates: [DuplicateGroup]
        public let sharedContainers: SharedContainers
        public let checkedApps: Int
        public let incomplete: [String]

        public init(
            duplicates: [DuplicateGroup],
            sharedContainers: SharedContainers,
            checkedApps: Int,
            incomplete: [String]
        ) {
            self.duplicates = duplicates
            self.sharedContainers = sharedContainers
            self.checkedApps = checkedApps
            self.incomplete = incomplete
        }
    }

    /// 固定保护说明：多副本与其他副本、群组容器始终保留。
    public static let retentionNote = "同 App 多份副本只处理选中项，其他副本保留；群组容器无法证明没有其他 App 在用，全部保留。本检查不删除、不移动、不移除任何内容。"

    /// 生产入口：只读检查当前用户 home 下的群组容器。
    public static func local(apps: [InstalledApp], deadlineSeconds: Double = 3) -> Report {
        scan(
            root: FileManager.default.homeDirectoryForCurrentUser,
            apps: apps,
            deadlineSeconds: deadlineSeconds
        )
    }

    /// 测试注入入口：root 由调用方提供，不访问真实 HOME。
    static func scan(
        root: URL,
        apps: [InstalledApp],
        deadlineSeconds: Double = 3,
        entryLimit: Int = 2000
    ) -> Report {
        let subjects = apps.map(UninstallAuditSubject.init)
        let budget = max(deadlineSeconds, 0)
        let deadline = ProcessInfo.processInfo.systemUptime + budget
        let rootPath = root.standardizedFileURL.path

        var groups: [String: [Copy]] = [:]
        var seen: [String: Set<String>] = [:]
        for subject in subjects {
            guard let bundleID = subject.bundleID else { continue }
            let standardized = URL(fileURLWithPath: subject.path).standardizedFileURL.path
            var paths = seen[bundleID] ?? []
            guard !paths.contains(standardized) else { continue }
            paths.insert(standardized)
            seen[bundleID] = paths
            groups[bundleID, default: []].append(Copy(
                id: standardized,
                name: subject.name,
                path: standardized
            ))
        }

        let duplicates: [DuplicateGroup] = groups.compactMap { bundleID, copies in
            guard copies.count > 1 else { return nil }
            let sorted = copies.sorted { lhs, rhs in
                if lhs.path != rhs.path { return lhs.path < rhs.path }
                return lhs.name < rhs.name
            }
            return DuplicateGroup(id: bundleID, bundleID: bundleID, copies: sorted)
        }.sorted { $0.bundleID < $1.bundleID }

        var incomplete: [String] = []
        func appendNote(_ note: String) {
            guard incomplete.count < 32, !incomplete.contains(note) else { return }
            incomplete.append(note)
        }

        let validBundleIDs = Set(groups.keys)
        var shared = SharedContainers(scanned: false, total: 0, possibleMatches: [])

        let components = ["Library", "Group Containers"]
        let relativeRoot = components.joined(separator: "/")
        switch UninstallPath.openDirectory(root: rootPath, components: components) {
        case .missing:
            break
        case .notRealDirectory:
            appendNote("群组容器目录是符号链接或非目录，未检查：\(relativeRoot)")
        case .unreadable:
            appendNote("群组容器目录无法读取：\(relativeRoot)")
        case .opened(let fd):
            guard let stream = fdopendir(fd) else {
                close(fd)
                appendNote("群组容器目录无法读取：\(relativeRoot)")
                break
            }
            let streamFD = Darwin.dirfd(stream)
            defer { closedir(stream) }
            var total = 0
            var matches: Set<String> = []
            var remaining = max(entryLimit, 0)

            while true {
                if ProcessInfo.processInfo.systemUptime >= deadline {
                    appendNote("群组容器检查超过时间预算（\(Int(budget)) 秒），结果不完整")
                    break
                }
                errno = 0
                guard let entry = readdir(stream) else {
                    if errno != 0 { appendNote("读取群组容器目录失败") }
                    break
                }
                let name = UninstallPath.entryName(entry)
                if name == "." || name == ".." { continue }
                if remaining <= 0 {
                    appendNote("群组容器达到条目上限（\(max(entryLimit, 0))），结果不完整")
                    break
                }
                remaining -= 1

                var status = stat()
                let statResult = name.withCString { fstatat(streamFD, $0, &status, AT_SYMLINK_NOFOLLOW) }
                guard statResult == 0 else { continue }
                let type = status.st_mode & S_IFMT
                if type == S_IFLNK { continue }
                guard type == S_IFDIR else { continue }
                total += 1
                guard !validBundleIDs.isEmpty else { continue }
                if validBundleIDs.contains(where: { name == "group." + $0 || name.contains($0) }) {
                    matches.insert(name)
                }
            }
            shared = SharedContainers(
                scanned: true,
                total: total,
                possibleMatches: matches.sorted()
            )
        }

        return Report(
            duplicates: duplicates,
            sharedContainers: shared,
            checkedApps: apps.count,
            incomplete: incomplete
        )
    }
}

// MARK: - F024 来源感知的卸载审查

/// F024 · 应用来源证据只读审查。
///
/// - 只结合 CLI 清单的 `source` / `uninstall_name` 与包内 `_MASReceipt/receipt`
///   **是否为常规文件**做分类，不读取收据内容、不校验签名、不执行卸载；
/// - 固定包内路径逐级 `openat(..., O_NOFOLLOW)`，符号链接不跟随；
/// - Info.plist 只读取有界上限内的大小并解析 Bundle ID 与版本；
/// - 分类结果：包内收据 → App Store；Homebrew 来源 → Homebrew cask（附 cask token）；
///   两者同时出现 → 来源证据冲突；其余 → 其他或未核验；包不可读取 → 无法核验；
/// - 未检测厂商官方卸载器、企业管控项或依赖关系，界面固定说明该边界。
public enum AppInstallSourceAudit {
    public enum Source: Equatable, Sendable {
        case appStore
        case homebrewCask(token: String?)
        case unverified
        case conflict
        case unreadable

        public var label: String {
            switch self {
            case .appStore: return "App Store（包内收据）"
            case .homebrewCask(let token):
                if let token, !token.isEmpty { return "Homebrew cask（\(token)）" }
                return "Homebrew cask"
            case .unverified: return "其他或未核验"
            case .conflict: return "来源证据冲突"
            case .unreadable: return "无法核验应用包"
            }
        }
    }

    public struct Entry: Identifiable, Equatable, Sendable {
        /// 标准化安装路径，稳定唯一。
        public let id: String
        public let name: String
        public let path: String
        public let bundleID: String?
        public let version: String?
        public let source: Source
        /// 固定线索文案，不包含收据内容、文件内容或任意命令输出。
        public let evidence: [String]

        public init(
            id: String,
            name: String,
            path: String,
            bundleID: String?,
            version: String?,
            source: Source,
            evidence: [String]
        ) {
            self.id = id
            self.name = name
            self.path = path
            self.bundleID = bundleID
            self.version = version
            self.source = source
            self.evidence = evidence
        }
    }

    public struct Report: Equatable, Sendable {
        public let entries: [Entry]
        public let incomplete: [String]

        public init(entries: [Entry], incomplete: [String]) {
            self.entries = entries
            self.incomplete = incomplete
        }

        public var checked: Int { entries.count }
    }

    public static let limitations: [String] = [
        "仅依据清单来源与包内收据存在性分类；收据存在不证明唯一安装渠道或可升级。",
        "未检测厂商官方卸载器、企业管控项与依赖关系；本版不执行卸载、不修改应用包。"
    ]

    private static let maxPlistBytes = 256 * 1024

    /// 生产入口：只读检查当前给出的应用清单。
    public static func local(apps: [InstalledApp], deadlineSeconds: Double = 5) -> Report {
        scan(apps: apps, deadlineSeconds: deadlineSeconds)
    }

    /// 测试注入入口：不访问清单以外路径，也不执行任何外部命令。
    static func scan(
        apps: [InstalledApp],
        deadlineSeconds: Double = 5,
        entryLimit: Int = 200
    ) -> Report {
        let budget = max(deadlineSeconds, 0)
        let deadline = ProcessInfo.processInfo.systemUptime + budget
        let limit = max(entryLimit, 0)
        var entries: [Entry] = []
        var incomplete: [String] = []
        var seen: Set<String> = []

        for (index, app) in apps.enumerated() {
            if entries.count >= limit || ProcessInfo.processInfo.systemUptime >= deadline {
                let remaining = apps.count - index
                incomplete.append("超过检查上限或时间预算，剩余 \(remaining) 项未检查")
                break
            }
            let subject = UninstallAuditSubject(app)
            let standardized = URL(fileURLWithPath: subject.path).standardizedFileURL.path
            guard seen.insert(standardized).inserted else { continue }

            let homebrew = subject.source?.lowercased() == "homebrew"
            let appSource = subject.source?.lowercased() == "app"
            let caskToken = homebrew ? UninstallAuditSubject.validEntryBaseName(subject.uninstallName) : nil

            var sourceClues: [String] = []
            if homebrew {
                sourceClues.append("CLI 清单来源为 Homebrew")
                if let caskToken { sourceClues.append("cask token：\(caskToken)") }
            } else if appSource {
                sourceClues.append("CLI 清单来源为 App")
            } else if subject.sourceInvalid {
                sourceClues.append("CLI 清单来源字段类型异常")
            } else if subject.source == nil {
                sourceClues.append("CLI 清单来源未知")
            } else {
                sourceClues.append("CLI 清单来源为其他值")
            }

            switch readBundleMetadata(at: standardized, includeReceipt: true) {
            case .failure(let failure):
                let reason: String
                switch failure {
                case .missing: reason = "应用包路径不存在"
                case .notRealDirectory: reason = "应用包路径是符号链接或非目录，未跟随"
                case .unreadable(let text): reason = text
                }
                entries.append(Entry(
                    id: standardized,
                    name: subject.name,
                    path: standardized,
                    bundleID: subject.bundleID,
                    version: nil,
                    source: .unreadable,
                    evidence: [reason] + sourceClues
                ))
            case .success(let metadata):
                let receipt = metadata.receipt ?? .unverifiable
                let receiptClue: String
                switch receipt {
                case .present:
                    receiptClue = "包内存在 MAS 收据文件（仅检查存在性，不读内容）"
                case .absent:
                    receiptClue = "包内未发现 MAS 收据"
                case .unverifiable:
                    receiptClue = "收据路径不可核验（未跟随链接或权限限制）"
                }
                let classification: Source
                switch (receipt, homebrew) {
                case (.present, true):
                    classification = .conflict
                case (.present, false):
                    classification = .appStore
                case (.absent, true), (.unverifiable, true):
                    classification = .homebrewCask(token: caskToken)
                case (.absent, false), (.unverifiable, false):
                    classification = .unverified
                }
                entries.append(Entry(
                    id: standardized,
                    name: subject.name,
                    path: standardized,
                    bundleID: metadata.bundleID ?? subject.bundleID,
                    version: metadata.version,
                    source: classification,
                    evidence: sourceClues + [receiptClue]
                ))
            }
        }

        return Report(entries: entries, incomplete: incomplete)
    }
}

// MARK: - F025 运行中或已变更审查

/// F025 · 应用包变更与运行占用只读审查。
///
/// - 快照只包含应用包目录身份（dev/ino）与 Info.plist 的 Bundle ID / 版本；
///   不校验签名、不读取收据内容、不计算大小、不执行卸载或退出进程；
/// - 应用包与 `Contents/Info.plist` 逐级 `O_NOFOLLOW`，符号链接或普通文件不当作应用包；
/// - 首次核对记录当前快照作为基准，再次核对时比较 Bundle ID、版本与目录身份；
///   任一缺失、不可读或已替换都保守标记，不当作未变更；
/// - 运行占用复用 `CandidateEvidenceProbe.openHandles` 的只读 lsof 探测，
///   只报告「检测到占用 / 未观察到 / 无法核验」，不识别进程名、不退出进程；
/// - 取消与预算耗尽映射为可读未知原因，不抛错、不阻塞。
public enum AppChangeRunningAudit {
    public struct BundleSnapshot: Equatable, Sendable {
        public let path: String
        public let bundleID: String
        public let version: String
        public let device: UInt64
        public let inode: UInt64

        public init(path: String, bundleID: String, version: String, device: UInt64, inode: UInt64) {
            self.path = path
            self.bundleID = bundleID
            self.version = version
            self.device = device
            self.inode = inode
        }
    }

    public enum SnapshotFailure: Equatable, Error, Sendable {
        case missing
        case notRealDirectory
        case unreadable(String)
    }

    public enum ChangeState: Equatable, Sendable {
        case baselineRecorded
        case unchanged
        case changed(String)
        case missing
        case unverifiable(String)

        public var label: String {
            switch self {
            case .baselineRecorded: "已记录基准（尚未比较）"
            case .unchanged: "与基准一致"
            case .changed(let reason): "已变更：\(reason)"
            case .missing: "应用包已不存在"
            case .unverifiable(let reason): "无法核验：\(reason)"
            }
        }
    }

    public enum RunningState: Equatable, Sendable {
        case inUse(String?)
        case notObserved
        case unknown(String)

        public var label: String {
            switch self {
            case .inUse(let text): text ?? "检测到占用"
            case .notObserved: "未观察到占用"
            case .unknown(let reason): "无法核验：\(reason)"
            }
        }
    }

    public struct Report: Equatable, Sendable {
        public let appName: String
        public let path: String
        public let baseline: BundleSnapshot?
        public let current: BundleSnapshot?
        public let change: ChangeState
        public let running: RunningState
        public let baselineRecordedNow: Bool
        public let checkedAt: Date

        public init(
            appName: String,
            path: String,
            baseline: BundleSnapshot?,
            current: BundleSnapshot?,
            change: ChangeState,
            running: RunningState,
            baselineRecordedNow: Bool,
            checkedAt: Date
        ) {
            self.appName = appName
            self.path = path
            self.baseline = baseline
            self.current = current
            self.change = change
            self.running = running
            self.baselineRecordedNow = baselineRecordedNow
            self.checkedAt = checkedAt
        }

        /// 建议：执行前重新检查；变更、缺失或无法核验时应重新扫描并跳过本项。
        public var recheckAdvice: String {
            switch change {
            case .baselineRecorded: "已记录本次基准；再次核对时才会比较变更，执行前仍需重新核验。"
            case .unchanged: "与基准相比未发现应用包变更；执行前仍需重新核验。"
            case .changed, .missing, .unverifiable: "执行前应重新扫描并跳过本项，不据此直接执行卸载。"
            }
        }
    }

    typealias OpenHandlesProbe = @Sendable (_ url: URL, _ deadline: TimeInterval) async -> CandidateEvidence.OpenHandles

    private static let maxPlistBytes = 256 * 1024
    private static let probeSliceSeconds: TimeInterval = 1.5

    /// 生产入口：只读核对一个应用包的当前状态与运行占用。
    public static func localReport(
        appName: String,
        path: String,
        baseline: BundleSnapshot?,
        deadlineSeconds: Double = 2,
        now: Date = Date()
    ) async -> Report {
        await evaluate(
            appName: appName,
            path: path,
            baseline: baseline,
            deadlineSeconds: deadlineSeconds,
            now: now
        ) { url, deadline in
            do {
                return try await CandidateEvidenceProbe.openHandles(at: url, deadline: deadline)
            } catch is CancellationError {
                return .unknown(.timeout)
            } catch {
                return .unknown(.unavailable)
            }
        }
    }

    /// 测试注入入口：不调用真实 lsof、不访问真实 HOME。
    static func evaluate(
        appName: String,
        path: String,
        baseline: BundleSnapshot?,
        deadlineSeconds: Double = 2,
        now: Date = Date(),
        probe: @escaping OpenHandlesProbe
    ) async -> Report {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        if Task.isCancelled {
            return Report(
                appName: appName,
                path: standardized,
                baseline: baseline,
                current: nil,
                change: .unverifiable("检查已取消"),
                running: .unknown("检查已取消"),
                baselineRecordedNow: false,
                checkedAt: now
            )
        }

        let overallDeadline = ProcessInfo.processInfo.systemUptime + max(deadlineSeconds, 0)
        let currentResult = readSnapshot(at: standardized)

        let effectiveBaseline: BundleSnapshot?
        let change: ChangeState
        let recordedNow: Bool
        if let baseline {
            effectiveBaseline = baseline
            change = compare(baseline: baseline, current: currentResult)
            recordedNow = false
        } else {
            switch currentResult {
            case .success(let snapshot):
                effectiveBaseline = snapshot
                change = .baselineRecorded
                recordedNow = true
            case .failure(.missing):
                effectiveBaseline = nil
                change = .missing
                recordedNow = false
            case .failure(.notRealDirectory):
                effectiveBaseline = nil
                change = .unverifiable("应用包路径不是真实目录")
                recordedNow = false
            case .failure(.unreadable(let reason)):
                effectiveBaseline = nil
                change = .unverifiable(reason)
                recordedNow = false
            }
        }

        let currentSnapshot: BundleSnapshot?
        if case .success(let snapshot) = currentResult { currentSnapshot = snapshot } else { currentSnapshot = nil }

        let running: RunningState
        if Task.isCancelled {
            running = .unknown("检查已取消")
        } else if currentSnapshot == nil {
            running = .unknown("应用包路径不可用，未检查运行状态")
        } else {
            let remaining = overallDeadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else {
                running = .unknown("检查时间预算已耗尽")
                return Report(
                    appName: appName,
                    path: standardized,
                    baseline: effectiveBaseline,
                    current: currentSnapshot,
                    change: change,
                    running: running,
                    baselineRecordedNow: recordedNow,
                    checkedAt: now
                )
            }
            let probeDeadline = ProcessInfo.processInfo.systemUptime + min(probeSliceSeconds, remaining)
            let outcome = await probe(URL(fileURLWithPath: standardized), probeDeadline)
            if Task.isCancelled {
                running = .unknown("检查已取消")
            } else {
                switch outcome {
                case .found:
                    running = .inUse("本次在当前用户可见进程中检测到打开项")
                case .notObserved:
                    running = .notObserved
                case .unknown(.timeout):
                    running = .unknown("检查超时")
                case .unknown:
                    running = .unknown("工具、权限或返回结果不可用")
                }
            }
        }

        return Report(
            appName: appName,
            path: standardized,
            baseline: effectiveBaseline,
            current: currentSnapshot,
            change: change,
            running: running,
            baselineRecordedNow: recordedNow,
            checkedAt: now
        )
    }

    /// 只读读取单个应用包快照；不跟随应用包、Contents 或 Info.plist 的符号链接。
    static func readSnapshot(at path: String) -> Result<BundleSnapshot, SnapshotFailure> {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        switch readBundleMetadata(at: standardized, includeReceipt: false) {
        case .failure(let failure):
            switch failure {
            case .missing: return .failure(.missing)
            case .notRealDirectory: return .failure(.notRealDirectory)
            case .unreadable(let reason): return .failure(.unreadable(reason))
            }
        case .success(let metadata):
            guard let bundleID = metadata.bundleID, let version = metadata.version else {
                return .failure(.unreadable("缺少 Bundle ID 或版本信息"))
            }
            return .success(BundleSnapshot(
                path: standardized,
                bundleID: bundleID,
                version: version,
                device: metadata.device,
                inode: metadata.inode
            ))
        }
    }

    static func compare(
        baseline: BundleSnapshot,
        current: Result<BundleSnapshot, SnapshotFailure>
    ) -> ChangeState {
        switch current {
        case .failure(.missing):
            return .missing
        case .failure(.notRealDirectory):
            return .changed("应用包路径已不是真实目录")
        case .failure(.unreadable(let reason)):
            return .unverifiable(reason)
        case .success(let snapshot):
            guard snapshot.path == baseline.path else {
                return .unverifiable("基准路径不一致")
            }
            if snapshot.bundleID != baseline.bundleID {
                return .changed("Bundle ID 已变化")
            }
            if snapshot.version != baseline.version {
                return .changed("版本已变化：\(baseline.version) → \(snapshot.version)")
            }
            if snapshot.device != baseline.device || snapshot.inode != baseline.inode {
                return .changed("应用包目录已被替换")
            }
            return .unchanged
        }
    }
}

// MARK: - F023 浏览器个人资料审查

/// F023 · 浏览器个人资料只读审查。
///
/// - 只读清点 Chrome、Edge、Brave、Chromium 固定资料目录的直接子目录；
/// - 按目录名区分个人资料（`Default` / `Profile *`）、共享/访客（`Guest Profile`）、
///   系统资料（`System Profile`）与未验证资料，不根据目录内容推断账户或登录身份；
/// - 只通过 `fstatat(..., AT_SYMLINK_NOFOLLOW)` 判断固定敏感条目是否存在，不打开
///   这些数据库或文件，不读取 Cookie、密码、扩展或自动填充内容；
/// - 符号链接与非常规条目跳过，不跟随；受条目上限与时间预算约束。
public enum BrowserProfileAudit {
    public enum Kind: Equatable, Sendable {
        case personal, shared, system, unverified

        public var label: String {
            switch self {
            case .personal: return "个人资料"
            case .shared: return "共享/访客资料"
            case .system: return "系统资料"
            case .unverified: return "未验证资料"
            }
        }
    }

    public struct Profile: Identifiable, Equatable, Sendable {
        /// home 相对路径，稳定唯一。
        public let id: String
        public let browser: String
        public let name: String
        public let path: String
        public let kind: Kind
        /// 固定敏感线索文案；仅来自条目存在性，不包含文件内容。
        public let sensitivity: [String]

        public init(
            id: String,
            browser: String,
            name: String,
            path: String,
            kind: Kind,
            sensitivity: [String]
        ) {
            self.id = id
            self.browser = browser
            self.name = name
            self.path = path
            self.kind = kind
            self.sensitivity = sensitivity
        }
    }

    public struct Browser: Identifiable, Equatable, Sendable {
        /// 固定浏览器名称，稳定唯一。
        public let id: String
        public let root: String
        public let scanned: Bool
        public let profiles: [Profile]

        public init(id: String, root: String, scanned: Bool, profiles: [Profile]) {
            self.id = id
            self.root = root
            self.scanned = scanned
            self.profiles = profiles
        }
    }

    public struct Report: Equatable, Sendable {
        public let browsers: [Browser]
        public let incomplete: [String]

        public init(browsers: [Browser], incomplete: [String]) {
            self.browsers = browsers
            self.incomplete = incomplete
        }
    }

    public static let sensitiveNote = "可能包含钱包、密钥或扩展数据，删除前先备份钱包。"
    public static let limitations: [String] = [
        "本批只读检查 Chrome、Edge、Brave、Chromium 的固定资料目录；Safari、Firefox 与其他位置未接入。",
        sensitiveNote
    ]

    private struct Spec {
        let name: String
        let components: [String]
        var relativeRoot: String { components.joined(separator: "/") }
    }

    private static let specs: [Spec] = [
        Spec(name: "Google Chrome", components: ["Library", "Application Support", "Google", "Chrome"]),
        Spec(name: "Microsoft Edge", components: ["Library", "Application Support", "Microsoft Edge"]),
        Spec(name: "Brave", components: ["Library", "Application Support", "BraveSoftware", "Brave-Browser"]),
        Spec(name: "Chromium", components: ["Library", "Application Support", "Chromium"])
    ]

    /// 生产入口：只读检查当前用户 home 下的固定浏览器资料目录。
    public static func local(deadlineSeconds: Double = 3) -> Report {
        scan(root: FileManager.default.homeDirectoryForCurrentUser, deadlineSeconds: deadlineSeconds)
    }

    /// 测试注入入口：root 由调用方提供，不访问真实 HOME。
    static func scan(
        root: URL,
        deadlineSeconds: Double = 3,
        entryLimit: Int = 200
    ) -> Report {
        let budget = max(deadlineSeconds, 0)
        let deadline = ProcessInfo.processInfo.systemUptime + budget
        let rootPath = root.standardizedFileURL.path
        var browsers: [Browser] = []
        var incomplete: [String] = []
        var stopped = false

        func appendNote(_ note: String) {
            guard incomplete.count < 32, !incomplete.contains(note) else { return }
            incomplete.append(note)
        }

        for spec in specs {
            if stopped { break }
            if ProcessInfo.processInfo.systemUptime >= deadline {
                appendNote("超过时间预算（\(Int(budget)) 秒），已停止检查")
                break
            }
            switch UninstallPath.openDirectory(root: rootPath, components: spec.components) {
            case .missing:
                browsers.append(Browser(id: spec.name, root: spec.relativeRoot, scanned: false, profiles: []))
                continue
            case .notRealDirectory:
                appendNote("\(spec.relativeRoot)：符号链接或非目录，未检查")
                browsers.append(Browser(id: spec.name, root: spec.relativeRoot, scanned: false, profiles: []))
                continue
            case .unreadable:
                appendNote("\(spec.relativeRoot)：无法读取")
                browsers.append(Browser(id: spec.name, root: spec.relativeRoot, scanned: false, profiles: []))
                continue
            case .opened(let fd):
                guard let stream = fdopendir(fd) else {
                    close(fd)
                    appendNote("\(spec.relativeRoot)：无法读取")
                    browsers.append(Browser(id: spec.name, root: spec.relativeRoot, scanned: false, profiles: []))
                    continue
                }
                let streamFD = Darwin.dirfd(stream)
                defer { closedir(stream) }
                var profiles: [Profile] = []
                var remaining = max(entryLimit, 0)

                while true {
                    if ProcessInfo.processInfo.systemUptime >= deadline {
                        appendNote("超过时间预算（\(Int(budget)) 秒），已停止检查")
                        stopped = true
                        break
                    }
                    errno = 0
                    guard let entry = readdir(stream) else {
                        if errno != 0 { appendNote("\(spec.relativeRoot)：读取目录失败") }
                        break
                    }
                    let name = UninstallPath.entryName(entry)
                    if name == "." || name == ".." { continue }
                    if remaining <= 0 {
                        appendNote("\(spec.name)：资料条目达到上限（\(max(entryLimit, 0))），结果不完整")
                        break
                    }
                    remaining -= 1

                    let relative = spec.relativeRoot + "/" + name
                    var status = stat()
                    let statResult = name.withCString { fstatat(streamFD, $0, &status, AT_SYMLINK_NOFOLLOW) }
                    guard statResult == 0 else { continue }
                    let type = status.st_mode & S_IFMT
                    if type == S_IFLNK {
                        if profileKind(name) != .unverified || profileLikeName(name) {
                            appendNote("跳过符号链接：\(relative)")
                        }
                        continue
                    }
                    guard type == S_IFDIR else { continue }

                    let kind = profileKind(name)
                    let profileFD = name.withCString {
                        openat(streamFD, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
                    }
                    guard profileFD >= 0 else {
                        profiles.append(Profile(
                            id: relative,
                            browser: spec.name,
                            name: name,
                            path: relative,
                            kind: .unverified,
                            sensitivity: []
                        ))
                        appendNote("无法读取资料目录：\(relative)")
                        continue
                    }
                    let sensitivity = inspectSensitivity(profileFD: profileFD)
                    close(profileFD)
                    profiles.append(Profile(
                        id: relative,
                        browser: spec.name,
                        name: name,
                        path: relative,
                        kind: kind,
                        sensitivity: sensitivity
                    ))
                }

                let sorted = profiles.sorted { lhs, rhs in
                    if lhs.name != rhs.name { return lhs.name < rhs.name }
                    return lhs.id < rhs.id
                }
                browsers.append(Browser(id: spec.name, root: spec.relativeRoot, scanned: true, profiles: sorted))
            }
        }

        return Report(browsers: browsers, incomplete: incomplete)
    }

    private static func profileLikeName(_ name: String) -> Bool {
        name == "Default" || name == "Guest Profile" || name == "System Profile" || name.hasPrefix("Profile ")
    }

    private static func profileKind(_ name: String) -> Kind {
        switch name {
        case "System Profile":
            return .system
        case "Guest Profile":
            return .shared
        case "Default":
            return .personal
        default:
            if name.hasPrefix("Profile "), name.count > "Profile ".count {
                return .personal
            }
            return .unverified
        }
    }

    /// 只检查固定敏感条目的存在性与类型，不打开文件，不读内容。
    private static func inspectSensitivity(profileFD: Int32) -> [String] {
        func entryType(_ name: String) -> mode_t? {
            var info = stat()
            let status = name.withCString { fstatat(profileFD, $0, &info, AT_SYMLINK_NOFOLLOW) }
            guard status == 0 else { return nil }
            return info.st_mode & S_IFMT
        }
        func isRegular(_ name: String) -> Bool { entryType(name) == S_IFREG }
        func isDirectory(_ name: String) -> Bool { entryType(name) == S_IFDIR }

        var evidence: [String] = []
        if isRegular("Login Data") || isRegular("Login Data For Account") {
            evidence.append("可能保存登录数据与密码")
        }
        if isDirectory("Local Extension Settings") || isDirectory("Extensions") {
            evidence.append("可能包含扩展数据")
        }
        var hasCookies = isRegular("Cookies")
        if !hasCookies, isDirectory("Network") {
            let networkFD = "Network".withCString {
                openat(profileFD, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            }
            if networkFD >= 0 {
                var info = stat()
                let status = "Cookies".withCString { fstatat(networkFD, $0, &info, AT_SYMLINK_NOFOLLOW) }
                if status == 0, (info.st_mode & S_IFMT) == S_IFREG { hasCookies = true }
                close(networkFD)
            }
        }
        if hasCookies {
            evidence.append("可能包含 Cookie 会话")
        }
        if isRegular("Web Data") {
            evidence.append("可能包含自动填充与支付线索（仅检查文件存在）")
        }
        return evidence
    }
}

// MARK: - F026 卸载后配置引用只读审查

/// F026 · 卸载后核对中的配置引用只读审查。
///
/// - 只扫描 home 下固定的 Shell 与 Hook/MCP 配置文件列表；
/// - 逐行查找所选应用的安装路径、Bundle ID 或应用名称引用，保留边界匹配，
///   避免把 `Foobar` 当作 `Foo`、把 `com.example.app2` 当作 `com.example.app`；
/// - 报告只保留配置相对路径、行号与匹配类型，不保留、不展示配置行内容或密钥；
/// - 只读普通文件，符号链接不跟随；配置大小、引用数量与整体时间预算均有上限；
/// - 不修改、不备份、不执行配置中的任何命令。
public enum AppConfigReferenceAudit {
    public enum MatchKind: Equatable, Sendable {
        case appPath, bundleID, appName

        public var label: String {
            switch self {
            case .appPath: return "应用路径"
            case .bundleID: return "Bundle ID"
            case .appName: return "应用名称（弱线索）"
            }
        }

        var idSuffix: String {
            switch self {
            case .appPath: return "path"
            case .bundleID: return "bundle"
            case .appName: return "name"
            }
        }
    }

    public struct Reference: Identifiable, Equatable, Sendable {
        public let id: String
        public let configPath: String
        public let lineNumber: Int
        public let kind: MatchKind

        public init(id: String, configPath: String, lineNumber: Int, kind: MatchKind) {
            self.id = id
            self.configPath = configPath
            self.lineNumber = lineNumber
            self.kind = kind
        }
    }

    public struct Report: Equatable, Sendable {
        public let appName: String
        public let bundleID: String?
        public let references: [Reference]
        public let checkedFiles: [String]
        public let incomplete: [String]

        public init(
            appName: String,
            bundleID: String?,
            references: [Reference],
            checkedFiles: [String],
            incomplete: [String]
        ) {
            self.appName = appName
            self.bundleID = bundleID
            self.references = references
            self.checkedFiles = checkedFiles
            self.incomplete = incomplete
        }
    }

    public static let note = "只保留配置文件名、行号与匹配类型，不展示或改写配置内容；不执行其中的命令。"
    public static let limitations: [String] = [
        note,
        "覆盖 home 下固定 Shell 与 Hook/MCP 配置文件；其他配置位置未接入。"
    ]

    /// 固定检查顺序：先 Shell 配置，再常用 Hook/MCP 配置。
    static let configPaths: [String] = [
        ".zshrc",
        ".zprofile",
        ".zshenv",
        ".bashrc",
        ".bash_profile",
        ".profile",
        ".config/fish/config.fish",
        ".claude/settings.json",
        ".codex/config.toml",
        ".cursor/mcp.json"
    ]

    private static let maxFileBytes = 256 * 1024
    private static let maxReferences = 64

    /// 生产入口：只读检查当前用户 home 下的固定配置文件。
    public static func local(
        appName: String,
        bundleID: String?,
        appPath: String,
        deadlineSeconds: Double = 2
    ) -> Report {
        scan(
            root: FileManager.default.homeDirectoryForCurrentUser,
            appName: appName,
            bundleID: bundleID,
            appPath: appPath,
            deadlineSeconds: deadlineSeconds
        )
    }

    /// 测试注入入口：root 由调用方提供，不访问真实 HOME。
    static func scan(
        root: URL,
        appName: String,
        bundleID: String?,
        appPath: String,
        deadlineSeconds: Double = 2
    ) -> Report {
        let validBundle = UninstallAuditSubject.validIdentifier(bundleID)
        let validName = UninstallAuditSubject.validEntryBaseName(appName)
        let trimmedPath = appPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let pathToken: String? = {
            guard trimmedPath.hasPrefix("/"), trimmedPath.count > 1, !trimmedPath.utf8.contains(0) else { return nil }
            return URL(fileURLWithPath: trimmedPath).standardizedFileURL.path
        }()
        let displayName = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let rootPath = root.standardizedFileURL.path

        guard pathToken != nil || validBundle != nil || validName != nil else {
            return Report(
                appName: displayName,
                bundleID: validBundle,
                references: [],
                checkedFiles: [],
                incomplete: ["应用信息无效，未检查配置引用"]
            )
        }

        let budget = max(deadlineSeconds, 0)
        let deadline = ProcessInfo.processInfo.systemUptime + budget
        var references: [Reference] = []
        var checkedFiles: [String] = []
        var incomplete: [String] = []
        var stopped = false

        func appendNote(_ note: String) {
            guard incomplete.count < 32, !incomplete.contains(note) else { return }
            incomplete.append(note)
        }

        for relative in configPaths {
            if stopped { break }
            if ProcessInfo.processInfo.systemUptime >= deadline {
                appendNote("超过时间预算（\(Int(budget)) 秒），已停止检查")
                break
            }
            let components = relative.split(separator: "/").map(String.init)
            guard let fileName = components.last else { continue }
            let parent = Array(components.dropLast())
            let parentFD: Int32
            switch UninstallPath.openDirectory(root: rootPath, components: parent) {
            case .missing:
                continue
            case .notRealDirectory:
                appendNote("跳过符号链接或非目录：\(parent.joined(separator: "/"))")
                continue
            case .unreadable:
                appendNote("无法读取配置目录：\(parent.joined(separator: "/"))")
                continue
            case .opened(let fd):
                parentFD = fd
            }
            defer { close(parentFD) }

            let fileFD = fileName.withCString {
                openat(parentFD, $0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            }
            guard fileFD >= 0 else {
                let code = errno
                if code == ENOENT { continue }
                if code == ELOOP {
                    appendNote("跳过符号链接：\(relative)")
                } else {
                    appendNote("无法读取配置：\(relative)")
                }
                continue
            }
            var fileInfo = stat()
            guard fstat(fileFD, &fileInfo) == 0 else {
                close(fileFD)
                appendNote("无法读取配置：\(relative)")
                continue
            }
            guard fileInfo.st_mode & S_IFMT == S_IFREG else {
                close(fileFD)
                appendNote("跳过非常规文件：\(relative)")
                continue
            }
            guard fileInfo.st_size <= Int64(maxFileBytes) else {
                close(fileFD)
                appendNote("配置超过读取上限：\(relative)")
                continue
            }
            let data: Data
            do {
                data = try readBoundedRegularFile(fd: fileFD, cap: maxFileBytes)
                close(fileFD)
            } catch {
                close(fileFD)
                appendNote("无法读取配置：\(relative)")
                continue
            }
            guard let text = String(data: data, encoding: .utf8), !data.contains(0) else {
                appendNote("跳过非文本配置：\(relative)")
                continue
            }
            checkedFiles.append(relative)

            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            for (index, line) in lines.enumerated() {
                if ProcessInfo.processInfo.systemUptime >= deadline {
                    appendNote("超过时间预算（\(Int(budget)) 秒），已停止检查")
                    stopped = true
                    break
                }
                let kind: MatchKind?
                if let pathToken, containsBoundaryToken(line, token: pathToken) {
                    kind = .appPath
                } else if let validBundle, containsBoundaryToken(line, token: validBundle) {
                    kind = .bundleID
                } else if let validName, containsBoundaryToken(line, token: validName) {
                    kind = .appName
                } else {
                    kind = nil
                }
                guard let kind else { continue }
                guard references.count < maxReferences else {
                    appendNote("配置引用超过上限（\(maxReferences)），部分引用未列出")
                    stopped = true
                    break
                }
                let lineNumber = index + 1
                references.append(Reference(
                    id: "\(relative)|\(lineNumber)|\(kind.idSuffix)",
                    configPath: relative,
                    lineNumber: lineNumber,
                    kind: kind
                ))
            }
        }

        return Report(
            appName: displayName,
            bundleID: validBundle,
            references: references,
            checkedFiles: checkedFiles,
            incomplete: incomplete
        )
    }

    private static func containsBoundaryToken(_ line: Substring, token: String) -> Bool {
        guard !token.isEmpty else { return false }
        var searchStart = line.startIndex
        while searchStart < line.endIndex,
              let range = line.range(of: token, range: searchStart..<line.endIndex) {
            let beforeOK: Bool
            if range.lowerBound == line.startIndex {
                beforeOK = true
            } else {
                beforeOK = !isIdentifierCharacter(line[line.index(before: range.lowerBound)])
            }
            let afterOK: Bool
            if range.upperBound == line.endIndex {
                afterOK = true
            } else {
                afterOK = !isIdentifierCharacter(line[range.upperBound])
            }
            if beforeOK && afterOK { return true }
            guard let next = line.index(range.lowerBound, offsetBy: 1, limitedBy: line.endIndex),
                  next > searchStart else { break }
            searchStart = next
        }
        return false
    }

    private static func isIdentifierCharacter(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first else { return false }
        let value = scalar.value
        return (0x30...0x39).contains(value)
            || (0x41...0x5A).contains(value)
            || (0x61...0x7A).contains(value)
            || value == 0x5F || value == 0x2E || value == 0x2D
    }
}

// MARK: - F027 废纸篓卸载联动只读审查

/// F027 · 废纸篓中的 App 只读联动审查。
///
/// - 只扫描用户废纸篓 `.Trash` 的直接子目录中名称以 `.app` 结尾的真实目录；
/// - 只读取转储应用包内的 Info.plist 元数据（Bundle ID 与版本），不读取其他内容；
/// - 符号链接、普通文件不跟随；条目、应用数量与时间预算均有上限；
/// - 本版只读：不清空废纸篓、不移除残留、不处理 Homebrew 记录，也不管理跳过或关闭提醒。
public enum TrashUninstallAudit {
    public enum AppStatus: Equatable, Sendable {
        case readable
        case unverifiable(String)

        public var label: String {
            switch self {
            case .readable: return "可读取应用包信息"
            case .unverifiable(let reason): return "无法核验：\(reason)"
            }
        }
    }

    public struct TrashedApp: Identifiable, Equatable, Sendable {
        /// home 相对路径（`.Trash/<name>`），稳定唯一。
        public let id: String
        public let name: String
        public let path: String
        public let bundleID: String?
        public let version: String?
        public let status: AppStatus

        public init(
            id: String,
            name: String,
            path: String,
            bundleID: String?,
            version: String?,
            status: AppStatus
        ) {
            self.id = id
            self.name = name
            self.path = path
            self.bundleID = bundleID
            self.version = version
            self.status = status
        }
    }

    public struct Report: Equatable, Sendable {
        public let trashScanned: Bool
        public let apps: [TrashedApp]
        public let incomplete: [String]

        public init(trashScanned: Bool, apps: [TrashedApp], incomplete: [String]) {
            self.trashScanned = trashScanned
            self.apps = apps
            self.incomplete = incomplete
        }
    }

    public static let note = "本版只读：不清空废纸篓、不移除残留、不处理 Homebrew 记录，也不管理跳过或关闭提醒。"

    /// 生产入口：只读检查当前用户废纸篓中的 App。
    public static func local(deadlineSeconds: Double = 2) -> Report {
        scan(root: FileManager.default.homeDirectoryForCurrentUser, deadlineSeconds: deadlineSeconds)
    }

    /// 测试注入入口：root 由调用方提供，不访问真实 HOME 或系统废纸篓。
    static func scan(
        root: URL,
        deadlineSeconds: Double = 2,
        entryLimit: Int = 2000,
        maxApps: Int = 64
    ) -> Report {
        let budget = max(deadlineSeconds, 0)
        let deadline = ProcessInfo.processInfo.systemUptime + budget
        let rootPath = root.standardizedFileURL.path
        var incomplete: [String] = []

        func appendNote(_ note: String) {
            guard incomplete.count < 32, !incomplete.contains(note) else { return }
            incomplete.append(note)
        }

        switch UninstallPath.openDirectory(root: rootPath, components: [".Trash"]) {
        case .missing:
            return Report(trashScanned: false, apps: [], incomplete: [])
        case .notRealDirectory:
            return Report(
                trashScanned: false,
                apps: [],
                incomplete: ["用户废纸篓目录是符号链接或非目录，未检查"]
            )
        case .unreadable:
            return Report(
                trashScanned: false,
                apps: [],
                incomplete: ["用户废纸篓目录无法读取"]
            )
        case .opened(let fd):
            guard let stream = fdopendir(fd) else {
                close(fd)
                return Report(
                    trashScanned: false,
                    apps: [],
                    incomplete: ["用户废纸篓目录无法读取"]
                )
            }
            let streamFD = Darwin.dirfd(stream)
            defer { closedir(stream) }
            var apps: [TrashedApp] = []
            var remaining = max(entryLimit, 0)
            let appLimit = max(maxApps, 0)

            while true {
                if ProcessInfo.processInfo.systemUptime >= deadline {
                    appendNote("超过时间预算（\(Int(budget)) 秒），已停止检查")
                    break
                }
                errno = 0
                guard let entry = readdir(stream) else {
                    if errno != 0 { appendNote("读取用户废纸篓目录失败") }
                    break
                }
                let name = UninstallPath.entryName(entry)
                if name == "." || name == ".." { continue }
                if remaining <= 0 {
                    appendNote("达到条目上限（\(max(entryLimit, 0))），结果不完整")
                    break
                }
                remaining -= 1

                var status = stat()
                let statResult = name.withCString { fstatat(streamFD, $0, &status, AT_SYMLINK_NOFOLLOW) }
                guard statResult == 0 else { continue }
                let type = status.st_mode & S_IFMT
                let looksLikeApp = name.lowercased().hasSuffix(".app")
                if type == S_IFLNK {
                    if looksLikeApp { appendNote("跳过符号链接：.Trash/\(name)") }
                    continue
                }
                guard type == S_IFDIR, looksLikeApp else { continue }
                guard apps.count < appLimit else {
                    appendNote("达到应用数量上限（\(appLimit)），结果不完整")
                    break
                }

                let relative = ".Trash/" + name
                let absolute = rootPath + "/" + relative
                let app: TrashedApp
                switch readBundleMetadata(at: absolute, includeReceipt: false) {
                case .success(let metadata):
                    app = TrashedApp(
                        id: relative,
                        name: name,
                        path: relative,
                        bundleID: metadata.bundleID,
                        version: metadata.version,
                        status: .readable
                    )
                case .failure(let failure):
                    let reason: String
                    switch failure {
                    case .missing: reason = "应用包路径不存在"
                    case .notRealDirectory: reason = "不是真实目录"
                    case .unreadable(let text): reason = text
                    }
                    app = TrashedApp(
                        id: relative,
                        name: name,
                        path: relative,
                        bundleID: nil,
                        version: nil,
                        status: .unverifiable(reason)
                    )
                }
                apps.append(app)
            }

            let sorted = apps.sorted { lhs, rhs in
                if lhs.name != rhs.name { return lhs.name < rhs.name }
                return lhs.id < rhs.id
            }
            return Report(trashScanned: true, apps: sorted, incomplete: incomplete)
        }
    }
}

// MARK: - 共享只读文件辅助

private enum UninstallPath {
    enum DirectoryOpen {
        case missing
        case notRealDirectory(String)
        case unreadable(String)
        case opened(Int32)
    }

    /// 从 root 起逐级 `O_NOFOLLOW` 打开真实目录；任一级是符号链接或非目录都拒绝。
    /// 返回的 fd 由调用方关闭（`.opened` 分支）。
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
            let type = info.st_mode & S_IFMT
            guard type == S_IFDIR else {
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

private enum ReceiptKind {
    case present, absent, unverifiable
}

private struct BundleMetadata {
    let bundleID: String?
    let version: String?
    let receipt: ReceiptKind?
    let device: UInt64
    let inode: UInt64
}

private enum BundleReadFailure: Error {
    case missing
    case notRealDirectory
    case unreadable(String)
}

/// 只读打开 `.app` 包读取元数据。全程不跟随符号链接，不读收据内容，不校验签名。
private func readBundleMetadata(
    at path: String,
    includeReceipt: Bool
) -> Result<BundleMetadata, BundleReadFailure> {
    guard path.hasPrefix("/"), !path.utf8.contains(0) else {
        return .failure(.unreadable("应用包路径无效"))
    }
    // macOS 上 O_NOFOLLOW|O_DIRECTORY 对符号链接会返回 ENOTDIR，先 lstat 区分
    // 「不存在」与「符号链接/普通文件」，避免把链接误报成缺失。
    var pathInfo = stat()
    if lstat(path, &pathInfo) != 0 {
        let code = errno
        if code == ENOENT || code == ENOTDIR { return .failure(.missing) }
        if code == EACCES || code == EPERM { return .failure(.unreadable("应用包目录没有读取权限")) }
        return .failure(.unreadable("应用包目录无法读取"))
    }
    guard pathInfo.st_mode & S_IFMT == S_IFDIR else {
        return .failure(.notRealDirectory)
    }

    let rootFD = path.withCString {
        Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    }
    guard rootFD >= 0 else {
        let code = errno
        switch code {
        case ENOENT: return .failure(.missing)
        case ELOOP, ENOTDIR: return .failure(.notRealDirectory)
        case EACCES, EPERM: return .failure(.unreadable("应用包目录没有读取权限"))
        default: return .failure(.unreadable("应用包目录无法读取"))
        }
    }
    defer { close(rootFD) }

    var rootInfo = stat()
    guard fstat(rootFD, &rootInfo) == 0,
          rootInfo.st_mode & S_IFMT == S_IFDIR,
          rootInfo.st_dev == pathInfo.st_dev,
          rootInfo.st_ino == pathInfo.st_ino else {
        return .failure(.notRealDirectory)
    }

    let contentsFD = "Contents".withCString {
        openat(rootFD, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    }
    guard contentsFD >= 0 else {
        let code = errno
        switch code {
        case ENOENT: return .failure(.unreadable("应用包缺少 Contents 目录"))
        case ELOOP, ENOTDIR: return .failure(.unreadable("Contents 不是真实目录"))
        default: return .failure(.unreadable("Contents 目录无法读取"))
        }
    }
    defer { close(contentsFD) }

    let plistFD = "Info.plist".withCString {
        openat(contentsFD, $0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    }
    guard plistFD >= 0 else {
        let code = errno
        if code == ELOOP { return .failure(.unreadable("Info.plist 是符号链接，未跟随")) }
        return .failure(.unreadable("无法读取应用包 Info.plist"))
    }
    let plistData: Data
    do {
        var plistInfo = stat()
        guard fstat(plistFD, &plistInfo) == 0, plistInfo.st_mode & S_IFMT == S_IFREG else {
            close(plistFD)
            return .failure(.unreadable("Info.plist 不是常规文件"))
        }
        guard plistInfo.st_size <= Int64(256 * 1024) else {
            close(plistFD)
            return .failure(.unreadable("Info.plist 超出读取上限"))
        }
        plistData = try readBoundedRegularFile(fd: plistFD, cap: 256 * 1024)
        close(plistFD)
    } catch {
        close(plistFD)
        return .failure(.unreadable("无法读取应用包 Info.plist"))
    }

    guard let parsed = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil),
          let info = parsed as? [String: Any] else {
        return .failure(.unreadable("应用包 Info.plist 无法解析"))
    }
    let bundleID = (info["CFBundleIdentifier"] as? String)?
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let version = (info["CFBundleShortVersionString"] as? String)?
        .trimmingCharacters(in: .whitespacesAndNewlines)

    var receipt: ReceiptKind?
    if includeReceipt {
        receipt = inspectReceipt(contentsFD: contentsFD)
    }

    return .success(BundleMetadata(
        bundleID: bundleID?.isEmpty == true ? nil : bundleID,
        version: version?.isEmpty == true ? nil : version,
        receipt: receipt,
        device: UInt64(rootInfo.st_dev),
        inode: UInt64(rootInfo.st_ino)
    ))
}

private func inspectReceipt(contentsFD: Int32) -> ReceiptKind {
    let directory = "_MASReceipt".withCString {
        openat(contentsFD, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    }
    guard directory >= 0 else {
        let code = errno
        if code == ENOENT { return .absent }
        return .unverifiable
    }
    defer { close(directory) }
    var info = stat()
    let status = "receipt".withCString { fstatat(directory, $0, &info, AT_SYMLINK_NOFOLLOW) }
    if status == 0 {
        return (info.st_mode & S_IFMT) == S_IFREG ? .present : .unverifiable
    }
    return errno == ENOENT ? .absent : .unverifiable
}

private enum BoundedFileReadError: Error {
    case tooLarge
    case readFailure
}

private func readBoundedRegularFile(fd: Int32, cap: Int) throws -> Data {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
        let count = Darwin.read(fd, &buffer, buffer.count)
        if count < 0 {
            if errno == EINTR { continue }
            throw BoundedFileReadError.readFailure
        }
        if count == 0 { break }
        data.append(contentsOf: buffer[0..<count])
        guard data.count <= cap else { throw BoundedFileReadError.tooLarge }
    }
    return data
}
