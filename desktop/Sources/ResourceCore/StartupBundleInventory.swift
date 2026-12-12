import Darwin
import Foundation

/// F028 · 所选本地 App 包内嵌启动项 / 后台服务的只读证据盘点。
///
/// 边界（依据 Apple 公开文档，见页面说明与交付报告）：
/// - 只在用户手动选择的单个 `.app` 包内，检查文档支持的内嵌位置：
///   `Contents/Library/LaunchAgents`、`Contents/Library/LaunchDaemons`、
///   `Contents/Library/LoginItems`；
/// - 归属以「文件确实位于所选包内」为证据，不按 Label/前缀猜测归属；
/// - 不执行包内 helper 可执行文件或脚本，不读取其命令参数或环境变量；
/// - 第三方是否已在系统登记，没有安全、通用的公开只读入口可枚举；登记状态一律
///   为未核验，不推断已登记 / 未登记；运行状态同样未核验。
///
/// 路径安全：从包根目录句柄开始，逐段 `openat`（`O_DIRECTORY|O_NOFOLLOW`）打开
/// `Contents`、`Library`、各 helper 目录与嵌套 `Contents`；任何中间段是符号链接
/// 都被 `O_NOFOLLOW` 拒绝（ELOOP），不会跟随到包外冒充归属。条目相对目录句柄打开后
/// 再 `fstat`，目录流式枚举，受条目上限、墙钟预算与取消标志约束。
public enum EmbeddedHelperKind: String, CaseIterable, Sendable, Equatable {
    case launchAgent
    case launchDaemon
    case loginItem

    public var title: String {
        switch self {
        case .launchAgent: "包内 LaunchAgent"
        case .launchDaemon: "包内 LaunchDaemon"
        case .loginItem: "包内登录项"
        }
    }

    /// `Contents/Library/` 之下的目录名。
    var dirName: String {
        switch self {
        case .launchAgent: "LaunchAgents"
        case .launchDaemon: "LaunchDaemons"
        case .loginItem: "LoginItems"
        }
    }
}

/// 系统登记状态。本功能不持有通用登记枚举入口，因此只有未核验一档。
public enum RegistrationState: Sendable, Equatable {
    case unverified

    public var title: String { "登记未核验" }
    public var detail: String { "第三方系统登记无通用公开只读入口；不推断已登记或未登记。" }
}

/// 一条包内 helper 证据。
public struct EmbeddedHelper: Identifiable, Sendable, Equatable {
    public let id: String
    public let kind: EmbeddedHelperKind
    public let label: String?
    public let fileName: String
    /// 包内相对路径，归属证据。
    public let relativePath: String
    /// 所选包内的绝对路径，仅用于定位证据文件。
    public let evidencePath: String
    public let state: StartupItemState
    public let registration: RegistrationState
    public let running: StartupRunningState

    public init(
        id: String,
        kind: EmbeddedHelperKind,
        label: String?,
        fileName: String,
        relativePath: String,
        evidencePath: String,
        state: StartupItemState,
        registration: RegistrationState,
        running: StartupRunningState
    ) {
        self.id = id
        self.kind = kind
        self.label = label
        self.fileName = fileName
        self.relativePath = relativePath
        self.evidencePath = evidencePath
        self.state = state
        self.registration = registration
        self.running = running
    }
}

/// 单个所选 App 的包内盘点结果。`complete` 为真仅当包结构可读且无坏条目。
public struct BundleInventory: Sendable, Equatable {
    public let appBundleURL: URL
    public let appBundleID: String?
    public let helpers: [EmbeddedHelper]
    public let complete: Bool
    public let issues: [String]

    public init(
        appBundleURL: URL,
        appBundleID: String?,
        helpers: [EmbeddedHelper],
        complete: Bool,
        issues: [String]
    ) {
        self.appBundleURL = appBundleURL
        self.appBundleID = appBundleID
        self.helpers = helpers
        self.complete = complete
        self.issues = issues
    }
}

public enum StartupBundleInventory {
    /// 整体读取预算（秒）。包内静态枚举通常远短于此。
    private static let defaultBudget: TimeInterval = 2.0
    private static let maxEntriesPerKind = 128
    private static let maxPlistBytes = 256 * 1024
    private static let readChunk = 64 * 1024

    public static func scan(
        appURL: URL,
        budget: TimeInterval? = nil
    ) async throws -> BundleInventory {
        try Task.checkCancellation()
        let root = appURL.standardizedFileURL
        guard root.isFileURL, root.path.hasSuffix(".app") else {
            return BundleInventory(
                appBundleURL: root, appBundleID: nil, helpers: [], complete: false,
                issues: ["所选条目不是 .app 应用包"]
            )
        }
        let deadline = ProcessInfo.processInfo.systemUptime + (budget ?? defaultBudget)

        let rootFd = openat(
            AT_FDCWD, root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK
        )
        guard rootFd >= 0 else {
            return BundleInventory(
                appBundleURL: root, appBundleID: nil, helpers: [], complete: false,
                issues: ["应用包无法打开：\(reason(errno))"]
            )
        }
        defer { close(rootFd) }

        let contents = openSubdir(parent: rootFd, name: "Contents")
        guard case .open(let contentsFd) = contents else {
            return BundleInventory(
                appBundleURL: root, appBundleID: nil, helpers: [], complete: false,
                issues: ["应用包缺少 Contents 目录，或中间路径为符号链接"]
            )
        }
        defer { close(contentsFd) }

        var issues: [String] = []
        let bundleID = readStringKey("CFBundleIdentifier", inDirectory: contentsFd, file: "Info.plist")
        if bundleID == nil { issues.append("未能读取应用包 CFBundleIdentifier") }

        var helpers: [EmbeddedHelper] = []
        for kind in EmbeddedHelperKind.allCases {
            try Task.checkCancellation()
            if expired(deadline) {
                issues.append("读取预算到期")
                break
            }
            let library = openSubdir(parent: contentsFd, name: "Library")
            guard case .open(let libraryFd) = library else {
                if case .error(let msg) = library { issues.append(msg) }
                continue
            }
            defer { close(libraryFd) }

            let kindDir = openSubdir(parent: libraryFd, name: kind.dirName)
            guard case .open(let kindFd) = kindDir else {
                if case .error(let msg) = kindDir { issues.append(msg) }
                continue
            }
            defer { close(kindFd) }

            try await enumerate(
                kind: kind, bundleRoot: root.path, directoryFd: kindFd,
                helpers: &helpers, issues: &issues, deadline: deadline
            )
        }

        return BundleInventory(
            appBundleURL: root, appBundleID: bundleID,
            helpers: helpers, complete: issues.isEmpty, issues: issues
        )
    }

    private enum DirOpen {
        case open(Int32)
        case absent
        case error(String)
    }

    /// 相对父目录句柄打开子目录；先 `lstat` 识别符号链接并拒绝，再以
    /// `O_NOFOLLOW|O_DIRECTORY` 打开，不跟随到包外。
    private static func openSubdir(parent: Int32, name: String) -> DirOpen {
        var status = stat()
        if fstatat(parent, name, &status, AT_SYMLINK_NOFOLLOW) == 0 {
            if (status.st_mode & S_IFMT) == S_IFLNK {
                return .error("路径含符号链接，归属不可核验：\(name)")
            }
        }
        let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK)
        if fd >= 0 { return .open(fd) }
        switch errno {
        case ENOENT, ENOTDIR: return .absent
        case ELOOP: return .error("路径含符号链接，归属不可核验：\(name)")
        case EACCES, EPERM: return .error("目录无读取权限：\(name)")
        default: return .error("目录不可用：\(name)（\(reason(errno))）")
        }
    }

    // fdopendir owns the duplicate on success; its caller must use closedir.
    // The borrowed file descriptor remains open on both success and failure.
    static func directoryStream(borrowing fd: Int32) -> UnsafeMutablePointer<DIR>? {
        let streamFD = fcntl(fd, F_DUPFD_CLOEXEC, 0)
        guard streamFD >= 0 else { return nil }
        guard let stream = fdopendir(streamFD) else { close(streamFD); return nil }
        return stream
    }

    private static func enumerate(
        kind: EmbeddedHelperKind, bundleRoot: String, directoryFd: Int32,
        helpers: inout [EmbeddedHelper], issues: inout [String], deadline: TimeInterval
    ) async throws {
        guard let dir = directoryStream(borrowing: directoryFd) else {
            issues.append("无法枚举 \(kind.title) 目录")
            return
        }
        defer { closedir(dir) }

        // The limit belongs to this directory, not the aggregate helper array.
        var visited = 0
        while true {
            try Task.checkCancellation()
            if expired(deadline) {
                issues.append("读取预算到期")
                return
            }
            errno = 0
            guard let entry = readdir(dir) else {
                let error = errno
                if error != 0 { issues.append("无法枚举 \(kind.title) 目录") }
                return
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<dirent>.size) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." { continue }
            if visited >= maxEntriesPerKind {
                issues.append("条目数达上限：\(kind.title)")
                return
            }
            visited += 1

            var entryStatus = stat()
            if fstatat(Darwin.dirfd(dir), name, &entryStatus, AT_SYMLINK_NOFOLLOW) == 0,
               (entryStatus.st_mode & S_IFMT) == S_IFLNK {
                issues.append("跳过符号链接：\(name)")
                continue
            }
            let entryFd = openat(Darwin.dirfd(dir), name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            guard entryFd >= 0 else {
                issues.append("跳过不可用条目：\(name)")
                continue
            }
            var status = stat()
            guard fstat(entryFd, &status) == 0 else {
                close(entryFd)
                issues.append("跳过不可用条目：\(name)")
                continue
            }
            let mode = status.st_mode & S_IFMT
            let relativePath = "Contents/Library/\(kind.dirName)/\(name)"
            let evidencePath = bundleRoot + "/" + relativePath

            switch kind {
            case .launchAgent, .launchDaemon:
                guard name.hasSuffix(".plist"), mode == S_IFREG else {
                    close(entryFd)
                    continue
                }
                let (dict, state) = plistDictionary(fd: entryFd)
                close(entryFd)
                let label = stringValue(dict?["Label"])
                if state != .configPresent || label == nil {
                    issues.append("包内 plist 异常：\(name)")
                }
                helpers.append(EmbeddedHelper(
                    id: evidencePath, kind: kind, label: label, fileName: name,
                    relativePath: relativePath, evidencePath: evidencePath,
                    state: state, registration: .unverified, running: .unverified
                ))

            case .loginItem:
                guard name.hasSuffix(".app"), mode == S_IFDIR else {
                    close(entryFd)
                    continue
                }
                let nested = openSubdir(parent: entryFd, name: "Contents")
                close(entryFd)
                guard case .open(let nestedContents) = nested else {
                    issues.append("登录项结构不完整：\(name)")
                    continue
                }
                defer { close(nestedContents) }
                let label = readStringKey("CFBundleIdentifier", inDirectory: nestedContents, file: "Info.plist")
                let state: StartupItemState = label == nil ? .malformedPlist : .configPresent
                if state != .configPresent { issues.append("登录项缺少 Bundle ID：\(name)") }
                helpers.append(EmbeddedHelper(
                    id: evidencePath, kind: kind, label: label, fileName: name,
                    relativePath: relativePath, evidencePath: evidencePath,
                    state: state, registration: .unverified, running: .unverified
                ))
            }
        }
    }

    /// 在给定目录句柄内打开文件并提取指定字符串键；不保留其余键。
    private static func readStringKey(_ key: String, inDirectory fd: Int32, file: String) -> String? {
        let fileFd = openat(fd, file, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fileFd >= 0 else { return nil }
        defer { close(fileFd) }
        var status = stat()
        guard fstat(fileFd, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG else { return nil }
        let (dict, _) = plistDictionary(fd: fileFd)
        return stringValue(dict?[key])
    }

    private static func stringValue(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }

    private static func plistDictionary(fd: Int32) -> ([String: Any]?, StartupItemState) {
        let readOutcome = readBounded(fd: fd, cap: maxPlistBytes)
        switch readOutcome {
        case .tooLarge, .readError:
            return (nil, .unreadable)
        case .success(let data):
            do {
                guard !data.isEmpty else { throw ParseError.empty }
                let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
                guard let dict = plist as? [String: Any] else { throw ParseError.shape }
                return (dict, .configPresent)
            } catch {
                return (nil, .malformedPlist)
            }
        }
    }

    private enum ReadOutcome {
        case success(Data)
        case tooLarge
        case readError
    }

    /// 分块有界读取；达到上限即返回 `.tooLarge`，不继续读入剩余字节。
    private static func readBounded(fd: Int32, cap: Int) -> ReadOutcome {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: readChunk)
        while true {
            let bytesRead = Darwin.read(fd, &buffer, buffer.count)
            if bytesRead < 0 {
                if errno == EINTR { continue }
                return .readError
            }
            if bytesRead == 0 { return .success(data) }
            if data.count + bytesRead > cap { return .tooLarge }
            data.append(buffer, count: bytesRead)
        }
    }

    private static func expired(_ deadline: TimeInterval) -> Bool {
        ProcessInfo.processInfo.systemUptime >= deadline
    }

    private static func reason(_ code: Int32) -> String {
        String(cString: strerror(code))
    }

    private enum ParseError: Error {
        case empty, shape
    }
}
