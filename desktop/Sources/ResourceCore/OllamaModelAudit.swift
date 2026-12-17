import Darwin
import Foundation

/// F135: read-only audit of the local Ollama model store metadata.
///
/// Responsibilities and boundaries:
/// - Only `manifests` and `blobs` below the injected Ollama model root are
///   inspected. Symlinks and special files are never followed.
/// - A manifest is a regular JSON file capped at 1 MB. Manifests that are
///   unreadable, oversized, malformed, or have an invalid layer shape are
///   skipped and recorded in `incomplete`; no model is invented for them.
/// - Blob sizes come from `fstat` on `blobs/sha256-<hex>` opened with
///   `O_NOFOLLOW`; no blob content is read. Duplicate digests are counted once.
/// - `logicalBytes` is the sum of verified readable regular blobs and is always
///   a non-nil lower bound for an emitted model (0 when none was found). Missing,
///   linked, or unreadable blobs increase `missingBlobs` and set `isPartial`.
///   `nil` is reserved for callers that construct a model without a scan result;
///   the scanner emits no model for an unreadable manifest.
/// - Filtering is based only on the manifest modification time. It is evidence
///   of a long-unchanged manifest, not proof that a model was never used.
/// - Nothing is deleted and the `ollama` executable is never launched.
public enum OllamaModelAudit {
    public struct Model: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let manifestModified: Date?
        public let logicalBytes: UInt64?
        public let missingBlobs: Int
        public let isPartial: Bool

        public init(
            id: String,
            name: String,
            manifestModified: Date?,
            logicalBytes: UInt64?,
            missingBlobs: Int,
            isPartial: Bool
        ) {
            self.id = id
            self.name = name
            self.manifestModified = manifestModified
            self.logicalBytes = logicalBytes
            self.missingBlobs = missingBlobs
            self.isPartial = isPartial
        }
    }

    public struct Report: Equatable, Sendable {
        public let models: [Model]
        public let incomplete: [String]

        public init(models: [Model], incomplete: [String]) {
            self.models = models
            self.incomplete = incomplete
        }
    }

    private struct WalkState {
        var paths: [String] = []
        var incomplete: [String] = []
        var remainingEntries = OllamaModelAudit.maxEntries
        var timedOut = false
        var hitFileCap = false
    }

    private enum ReadOutcome {
        case success(Data)
        case tooLarge
        case readError
    }

    private static let maxManifestBytes = 1024 * 1024
    private static let readChunk = 64 * 1024
    private static let maxManifestFiles = 4000
    private static let maxEntries = 20_000
    private static let maxDepth = 16

    public static func local() -> Report {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let root = home
            .appendingPathComponent(".ollama", isDirectory: true)
            .appendingPathComponent("models", isDirectory: true)
        return scan(root: root)
    }

    public static func scan(root: URL, limit: Int = 500, deadlineSeconds: Double = 4) -> Report {
        // Values <= 0 mean no model may be returned; this is a caller cap, not a failed scan.
        guard limit > 0 else { return Report(models: [], incomplete: []) }
        guard root.isFileURL, let canonical = realpath(root.path, nil) else {
            return Report(models: [], incomplete: [])
        }
        let rootPath = String(cString: canonical)
        free(canonical)

        let rootFD = open(rootPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else {
            let code = errno
            if code == ENOENT || code == ENOTDIR { return Report(models: [], incomplete: []) }
            return Report(models: [], incomplete: ["模型目录无法读取"])
        }
        defer { close(rootFD) }

        var manifestsInfo = stat()
        guard fstatat(rootFD, "manifests", &manifestsInfo, AT_SYMLINK_NOFOLLOW) == 0 else {
            let code = errno
            if code == ENOENT { return Report(models: [], incomplete: []) }
            return Report(models: [], incomplete: ["无法读取 manifests 目录状态"])
        }
        let manifestsKind = manifestsInfo.st_mode & S_IFMT
        if manifestsKind == S_IFLNK {
            return Report(models: [], incomplete: ["manifests 目录为符号链接，未跟随"])
        }
        guard manifestsKind == S_IFDIR else {
            return Report(models: [], incomplete: ["manifests 不是目录"])
        }
        let manifestsFD = openat(rootFD, "manifests", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard manifestsFD >= 0 else {
            return Report(models: [], incomplete: ["manifests 目录无法打开"])
        }
        defer { close(manifestsFD) }
        var openedManifests = stat()
        guard fstat(manifestsFD, &openedManifests) == 0,
              openedManifests.st_dev == manifestsInfo.st_dev,
              openedManifests.st_ino == manifestsInfo.st_ino else {
            return Report(models: [], incomplete: ["manifests 目录已变更或无法核验"])
        }

        let deadline = ProcessInfo.processInfo.systemUptime + max(0, deadlineSeconds)
        guard ProcessInfo.processInfo.systemUptime < deadline else {
            return Report(models: [], incomplete: ["读取超时"])
        }

        var walk = WalkState()
        walkManifests(
            fd: manifestsFD,
            device: openedManifests.st_dev,
            prefix: "",
            depth: 0,
            deadline: deadline,
            state: &walk
        )

        var blobsFD: Int32 = -1
        defer { if blobsFD >= 0 { close(blobsFD) } }
        var blobsProblem: String?
        var blobsInfo = stat()
        if fstatat(rootFD, "blobs", &blobsInfo, AT_SYMLINK_NOFOLLOW) == 0 {
            let kind = blobsInfo.st_mode & S_IFMT
            if kind == S_IFLNK {
                blobsProblem = "blobs 目录为符号链接，未跟随"
            } else if kind == S_IFDIR {
                let fd = openat(rootFD, "blobs", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if fd >= 0 {
                    var opened = stat()
                    if fstat(fd, &opened) == 0,
                       opened.st_dev == blobsInfo.st_dev,
                       opened.st_ino == blobsInfo.st_ino {
                        blobsFD = fd
                    } else {
                        close(fd)
                        blobsProblem = "blobs 目录已变更或无法核验"
                    }
                } else {
                    blobsProblem = "blobs 目录无法打开"
                }
            } else {
                blobsProblem = "blobs 不是目录"
            }
        } else {
            let code = errno
            blobsProblem = code == ENOENT ? "未找到 blobs 目录" : "无法读取 blobs 目录状态"
        }

        var incomplete = walk.incomplete
        if walk.timedOut {
            incomplete.append("读取超时，模型清单可能不完整")
        }
        var paths = walk.paths.sorted()
        if paths.count > limit {
            incomplete.append("模型数量超过上限 \(limit)，仅显示前 \(limit) 个")
            paths = Array(paths.prefix(limit))
        }
        if let blobsProblem, !paths.isEmpty {
            incomplete.append(blobsProblem)
        }

        var models: [Model] = []
        for relative in paths {
            if ProcessInfo.processInfo.systemUptime >= deadline {
                incomplete.append("读取超时，其余模型未解析")
                break
            }
            let opened = openManifestFile(relative: relative, under: manifestsFD)
            guard let fd = opened.fd else {
                incomplete.append("\(relative)：\(opened.failure ?? "清单不可读")")
                continue
            }
            let readOutcome = readBounded(fd: fd, cap: maxManifestBytes)
            close(fd)

            let data: Data
            switch readOutcome {
            case .success(let value):
                data = value
            case .tooLarge:
                incomplete.append("\(relative)：清单超过 1 MB 上限")
                continue
            case .readError:
                incomplete.append("\(relative)：清单读取失败")
                continue
            }
            guard let digests = parseManifest(data) else {
                incomplete.append("\(relative)：清单 JSON 无效或结构不完整")
                continue
            }

            var seenDigests = Set<String>()
            var seenBlobs = Set<String>()
            var blobNames: [String] = []
            var missing = 0
            var unrecognized = false
            for digest in digests {
                let trimmed = digest.trimmingCharacters(in: .whitespacesAndNewlines)
                guard seenDigests.insert(trimmed).inserted else { continue }
                guard let blob = blobName(for: trimmed) else {
                    missing += 1
                    unrecognized = true
                    continue
                }
                guard seenBlobs.insert(blob).inserted else { continue }
                blobNames.append(blob)
            }
            if unrecognized {
                incomplete.append("\(relative)：清单包含无法识别的 blob 摘要")
            }

            var total: UInt64 = 0
            var overflowed = false
            if blobsFD < 0 {
                missing += blobNames.count
            } else {
                for (index, blob) in blobNames.enumerated() {
                    if ProcessInfo.processInfo.systemUptime >= deadline {
                        missing += blobNames.count - index
                        incomplete.append("\(relative)：读取超时，blob 统计不完整")
                        break
                    }
                    let blobFD = openat(
                        blobsFD,
                        blob,
                        O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
                    )
                    guard blobFD >= 0 else {
                        missing += 1
                        continue
                    }
                    var blobStatus = stat()
                    let statOK = fstat(blobFD, &blobStatus)
                    close(blobFD)
                    guard statOK == 0, (blobStatus.st_mode & S_IFMT) == S_IFREG else {
                        missing += 1
                        continue
                    }
                    let (sum, overflow) = total.addingReportingOverflow(UInt64(max(0, blobStatus.st_size)))
                    if overflow {
                        total = .max
                        if !overflowed {
                            overflowed = true
                            incomplete.append("\(relative)：blob 大小合计超出可表示范围")
                        }
                    } else {
                        total = sum
                    }
                }
            }

            models.append(Model(
                id: relative,
                name: displayName(for: relative),
                manifestModified: opened.modified,
                logicalBytes: total,
                missingBlobs: missing,
                isPartial: missing > 0 || overflowed
            ))
        }

        return Report(models: sortModels(models), incomplete: incomplete)
    }

    /// Filter models whose manifest was last modified at least `days` days before `now`.
    /// Values `<= 0` are treated as 0 days: every model with a non-future modification
    /// time is eligible. Models without a manifest modification time are never candidates.
    /// This is evidence about the manifest timestamp only, not actual model usage.
    public static func candidates(_ report: Report, olderThanDays days: Int, now: Date = Date()) -> [Model] {
        let threshold = Double(max(0, days)) * 86_400
        let filtered = report.models.filter { model in
            guard let modified = model.manifestModified else { return false }
            return now.timeIntervalSince(modified) >= threshold
        }
        return sortModels(filtered)
    }

    private static func walkManifests(
        fd: Int32,
        device: dev_t,
        prefix: String,
        depth: Int,
        deadline: Double,
        state: inout WalkState
    ) {
        let label = prefix.isEmpty ? "manifests" : prefix
        guard depth < maxDepth else {
            state.incomplete.append("目录层级过深：\(label)")
            return
        }
        guard ProcessInfo.processInfo.systemUptime < deadline else {
            state.timedOut = true
            return
        }
        let copy = fcntl(fd, F_DUPFD_CLOEXEC, 0)
        guard copy >= 0 else {
            state.incomplete.append("无法枚举目录：\(label)")
            return
        }
        guard let stream = fdopendir(copy) else {
            close(copy)
            state.incomplete.append("无法枚举目录：\(label)")
            return
        }
        defer { closedir(stream) }

        while true {
            if ProcessInfo.processInfo.systemUptime >= deadline {
                state.timedOut = true
                return
            }
            if state.remainingEntries <= 0 {
                state.incomplete.append("条目数达上限")
                return
            }
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { state.incomplete.append("无法读取目录：\(label)") }
                return
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
                    String(validatingCString: $0)
                }
            }
            guard let name else {
                state.incomplete.append("存在无法解码的条目名")
                continue
            }
            if name == "." || name == ".." { continue }
            state.remainingEntries -= 1
            let relative = prefix.isEmpty ? name : prefix + "/" + name

            var info = stat()
            guard fstatat(Darwin.dirfd(stream), name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                state.incomplete.append("无法读取条目：\(relative)")
                continue
            }
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                let child = openat(
                    Darwin.dirfd(stream),
                    name,
                    O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
                )
                guard child >= 0 else {
                    state.incomplete.append("无法打开目录：\(relative)")
                    continue
                }
                var opened = stat()
                guard fstat(child, &opened) == 0,
                      opened.st_dev == device,
                      opened.st_dev == info.st_dev,
                      opened.st_ino == info.st_ino else {
                    close(child)
                    state.incomplete.append("目录已变更或无法核验：\(relative)")
                    continue
                }
                walkManifests(
                    fd: child,
                    device: device,
                    prefix: relative,
                    depth: depth + 1,
                    deadline: deadline,
                    state: &state
                )
                close(child)
                if state.timedOut || state.hitFileCap || state.remainingEntries <= 0 {
                    return
                }
            case S_IFREG:
                if state.paths.count >= maxManifestFiles {
                    state.hitFileCap = true
                    state.incomplete.append("模型清单数量达上限")
                    return
                }
                state.paths.append(relative)
            default:
                state.incomplete.append("跳过非普通文件：\(relative)")
            }
        }
    }

    private static func openManifestFile(
        relative: String,
        under manifestsFD: Int32
    ) -> (fd: Int32?, modified: Date?, failure: String?) {
        let parts = relative.split(separator: "/").map(String.init)
        guard let leaf = parts.last, !leaf.isEmpty else {
            return (nil, nil, "清单路径无效")
        }
        var current = manifestsFD
        var owned = false
        for component in parts.dropLast() {
            var info = stat()
            guard fstatat(current, component, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                if owned { close(current) }
                return (nil, nil, "清单所在目录无法读取")
            }
            let kind = info.st_mode & S_IFMT
            if kind == S_IFLNK {
                if owned { close(current) }
                return (nil, nil, "清单路径包含符号链接")
            }
            guard kind == S_IFDIR else {
                if owned { close(current) }
                return (nil, nil, "清单路径不是目录")
            }
            let next = openat(current, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else {
                if owned { close(current) }
                return (nil, nil, "清单目录无法打开")
            }
            if owned { close(current) }
            current = next
            owned = true
        }
        defer { if owned { close(current) } }

        var info = stat()
        guard fstatat(current, leaf, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            return (nil, nil, "清单文件无法读取")
        }
        let kind = info.st_mode & S_IFMT
        if kind == S_IFLNK { return (nil, nil, "跳过符号链接清单") }
        guard kind == S_IFREG else { return (nil, nil, "跳过非普通文件清单") }

        let fd = openat(current, leaf, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return (nil, nil, "清单文件无法打开") }
        var opened = stat()
        guard fstat(fd, &opened) == 0, (opened.st_mode & S_IFMT) == S_IFREG else {
            close(fd)
            return (nil, nil, "清单文件无法核验")
        }
        if opened.st_size > Int64(maxManifestBytes) {
            close(fd)
            return (nil, nil, "清单超过 1 MB 上限")
        }
        return (fd, modificationDate(of: opened), nil)
    }

    private static func parseManifest(_ data: Data) -> [String]? {
        guard !data.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any],
              let layers = dict["layers"] as? [Any] else {
            return nil
        }
        var digests: [String] = []
        for layerAny in layers {
            guard let layer = layerAny as? [String: Any],
                  let digest = layer["digest"] as? String else {
                return nil
            }
            digests.append(digest)
        }
        if let config = dict["config"] as? [String: Any],
           let digest = config["digest"] as? String {
            digests.append(digest)
        }
        return digests
    }

    private static func blobName(for digest: String) -> String? {
        let trimmed = digest.trimmingCharacters(in: .whitespacesAndNewlines)
        let hex: Substring
        if trimmed.hasPrefix("sha256:") {
            hex = trimmed.dropFirst(7)
        } else if trimmed.hasPrefix("sha256-") {
            hex = trimmed.dropFirst(7)
        } else {
            return nil
        }
        guard !hex.isEmpty, hex.utf8.allSatisfy({ byte in
            (byte >= 48 && byte <= 57)
                || (byte >= 65 && byte <= 70)
                || (byte >= 97 && byte <= 102)
        }) else {
            return nil
        }
        return "sha256-" + hex
    }

    private static func displayName(for relativePath: String) -> String {
        let libraryPrefix = "registry.ollama.ai/library/"
        if relativePath.hasPrefix(libraryPrefix) {
            let remainder = String(relativePath.dropFirst(libraryPrefix.count))
            let parts = remainder.split(separator: "/").map(String.init)
            guard parts.count >= 2 else { return remainder }
            return parts.dropLast().joined(separator: "/") + ":" + parts[parts.count - 1]
        }
        let parts = relativePath.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return relativePath }
        return parts.dropLast().joined(separator: "/") + ":" + parts[parts.count - 1]
    }

    private static func sortModels(_ models: [Model]) -> [Model] {
        models.sorted { lhs, rhs in
            if lhs.manifestModified != rhs.manifestModified {
                guard let left = lhs.manifestModified else { return false }
                guard let right = rhs.manifestModified else { return true }
                return left > right
            }
            if lhs.name != rhs.name { return lhs.name < rhs.name }
            return lhs.id < rhs.id
        }
    }

    private static func readBounded(fd: Int32, cap: Int) -> ReadOutcome {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: readChunk)
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                return .readError
            }
            if count == 0 { return .success(data) }
            if data.count + count > cap { return .tooLarge }
            data.append(buffer, count: count)
        }
    }

    private static func modificationDate(of status: stat) -> Date {
        Date(
            timeIntervalSince1970: Double(status.st_mtimespec.tv_sec)
                + Double(status.st_mtimespec.tv_nsec) / 1_000_000_000
        )
    }
}
