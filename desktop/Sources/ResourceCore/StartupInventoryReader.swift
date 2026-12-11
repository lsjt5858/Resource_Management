import Darwin
import Foundation

/// 测试或调用方注入的来源。生产调用不传 `sources`，由 ``StartupDomain/defaultRoot``
/// 解析三个固定目录。
public struct StartupInventorySource: Sendable, Equatable {
    public let domain: StartupDomain
    public let root: URL

    public init(domain: StartupDomain, root: URL) {
        self.domain = domain
        self.root = root.standardizedFileURL
    }
}

/// 有界、只读、可取消的 launchd 配置盘点器。
///
/// 读取实现（避免元数据→打开之间的竞态，也避免一次物化整目录）：
/// - 先 `openat(AT_FDCWD, …, O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_NONBLOCK)` 打开
///   来源目录；条目一律 `openat(dirfd, …)` 相对目录句柄打开，不晚绑定绝对路径；
/// - 条目打开后 `fstat` 判定常规文件；符号链接被 `O_NOFOLLOW` 拒绝，FIFO/目录/
///   套接字按非常规文件跳过；
/// - 文件按固定上限分块 `read`，超限即终止，不整体读入；
/// - 目录流式扫描，逐条检查取消标志与墙钟预算；条目数达上限即停止；
/// - 全程不派生进程，不执行 plist 引用的任何程序或脚本；
/// - 取消通过 `Task.checkCancellation()` 传播，抛出 `CancellationError`。
public enum StartupInventoryReader {
    /// 整体读取预算（秒）。三个小目录的静态枚举通常远短于此。
    public static let defaultBudget: TimeInterval = 2.0
    /// 单来源条目上限，防止异常大目录拖慢页面。
    private static let maxItemsPerSource = 512
    /// 单个 plist 的读取上限；超限按不可读处理，不整体读入内存。
    private static let maxPlistBytes = 256 * 1024
    private static let readChunk = 64 * 1024

    public static func inventory(
        sources: [StartupInventorySource]? = nil,
        budget: TimeInterval? = nil
    ) async throws -> StartupInventory {
        let resolved = sources ?? StartupDomain.allCases.map {
            StartupInventorySource(domain: $0, root: $0.defaultRoot)
        }
        let deadline = ProcessInfo.processInfo.systemUptime + (budget ?? defaultBudget)
        var items: [StartupItem] = []
        var reports: [StartupSourceReport] = []

        for source in resolved {
            try Task.checkCancellation()
            if ProcessInfo.processInfo.systemUptime >= deadline {
                reports.append(StartupSourceReport(
                    domain: source.domain, rootPath: source.root.path,
                    outcome: .expired, itemCount: 0
                ))
                continue
            }
            let (report, sourceItems) = try await read(source, deadline: deadline)
            items.append(contentsOf: sourceItems)
            reports.append(report)
        }

        // 有界收集完成后再做稳定排序；排序不影响目录扫描的上限与流式行为。
        let domainOrder = Dictionary(uniqueKeysWithValues: StartupDomain.allCases.enumerated().map { ($0.element, $0.offset) })
        items.sort { lhs, rhs in
            if domainOrder[lhs.domain] != domainOrder[rhs.domain] {
                return (domainOrder[lhs.domain] ?? 0) < (domainOrder[rhs.domain] ?? 0)
            }
            return lhs.fileName.localizedStandardCompare(rhs.fileName) == .orderedAscending
        }

        let complete = reports.allSatisfy { $0.outcome == .readComplete }
        return StartupInventory(
            items: items, sources: reports, complete: complete, readAt: Date()
        )
    }

    private static func read(
        _ source: StartupInventorySource, deadline: TimeInterval
    ) async throws -> (StartupSourceReport, [StartupItem]) {
        let root = source.root.standardizedFileURL
        let dirfd = openat(
            AT_FDCWD, root.path,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK
        )
        if dirfd < 0 {
            let code = errno
            return (report(source, root, directoryOutcome(code), 0), [])
        }
        guard let dir = fdopendir(dirfd) else {
            close(dirfd)
            return (report(source, root, .unreadable("无法打开目录"), 0), [])
        }
        defer { closedir(dir) }

        var items: [StartupItem] = []
        var partial = false
        while let entry = readdir(dir) {
            try Task.checkCancellation()
            if ProcessInfo.processInfo.systemUptime >= deadline {
                partial = true
                break
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<dirent>.size) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." { continue }
            guard name.hasSuffix(".plist") else { continue }
            if items.count >= maxItemsPerSource {
                partial = true
                break
            }

            let itemPath = root.appendingPathComponent(name).path
            let fd = openat(Darwin.dirfd(dir), name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            if fd < 0 {
                let code = errno
                switch code {
                case ENOENT:
                    // 列目录后、打开前条目消失：不凭空记一条缺失配置。
                    partial = true
                case ELOOP:
                    // 符号链接被 O_NOFOLLOW 拒绝，不跟随。
                    partial = true
                case EACCES, EPERM:
                    items.append(unreadableItem(domain: source.domain, fileName: name, path: itemPath))
                    partial = true
                default:
                    items.append(unreadableItem(domain: source.domain, fileName: name, path: itemPath))
                    partial = true
                }
                continue
            }

            var status = stat()
            guard fstat(fd, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG else {
                close(fd)
                // FIFO、目录、套接字等非常规文件：跳过并记为部分读取。
                partial = true
                continue
            }

            let readOutcome = readBounded(fd: fd, cap: maxPlistBytes)
            close(fd)
            switch readOutcome {
            case .success(let data):
                let item = parse(data: data, domain: source.domain, fileName: name, path: itemPath)
                if item.state != .configPresent { partial = true }
                items.append(item)
            case .tooLarge, .readError:
                items.append(unreadableItem(domain: source.domain, fileName: name, path: itemPath))
                partial = true
            }
        }

        let outcome: StartupSourceOutcome = partial ? .partiallyRead : .readComplete
        return (report(source, root, outcome, items.count), items)
    }

    private static func directoryOutcome(_ code: Int32) -> StartupSourceOutcome {
        switch code {
        case ENOENT:
            return .directoryMissing
        case ENOTDIR:
            return .directoryMissing
        case EACCES, EPERM:
            return .unreadable("目录无读取权限")
        case ELOOP:
            return .unreadable("路径为符号链接")
        default:
            return .unreadable(String(cString: strerror(code)))
        }
    }

    private static func report(
        _ source: StartupInventorySource, _ root: URL,
        _ outcome: StartupSourceOutcome, _ count: Int
    ) -> StartupSourceReport {
        StartupSourceReport(
            domain: source.domain, rootPath: root.path, outcome: outcome, itemCount: count
        )
    }

    private static func unreadableItem(
        domain: StartupDomain, fileName: String, path: String
    ) -> StartupItem {
        StartupItem(
            id: domain.rawValue + ":" + path,
            domain: domain,
            label: nil,
            fileName: fileName,
            plistPath: path,
            state: .unreadable,
            running: .unverified
        )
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

    private static func parse(
        data: Data, domain: StartupDomain, fileName: String, path: String
    ) -> StartupItem {
        let label: String?
        let state: StartupItemState

        do {
            guard !data.isEmpty else { throw ParseError.empty }
            let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
            // 只取 Label；其余键（Program / ProgramArguments / EnvironmentVariables 等）
            // 不保留、不展示。
            guard let dict = plist as? [String: Any] else { throw ParseError.shape }
            let candidate = (dict["Label"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let candidate, !candidate.isEmpty else { throw ParseError.label }
            label = candidate
            state = .configPresent
        } catch {
            label = nil
            state = .malformedPlist
        }

        return StartupItem(
            id: domain.rawValue + ":" + path,
            domain: domain,
            label: label,
            fileName: fileName,
            plistPath: path,
            state: state,
            running: .unverified
        )
    }

    private enum ParseError: Error {
        case empty, shape, label
    }
}
