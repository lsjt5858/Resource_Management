import Darwin
import Foundation

/// F010 · Parallels 虚拟磁盘占用只读盘点。
///
/// 只读扫描默认位置 `~/Parallels` 与 `~/Documents/Parallels` 下直接的 `.pvm` 包，
/// 及其直接的 `.hdd` 虚拟磁盘条目并统计逻辑大小：
/// - 不判定虚拟机是否关机、磁盘布局是否受支持或空闲块比例；
/// - 不调用 `prl_disk_tool`、不回收空间、不删除或修改虚拟机与磁盘文件；
/// - 符号链接不跟随，递归统计受深度、条目上限与时间预算约束，部分结果显示已测下界。
public enum ParallelsVMDiskAudit {
    public struct Disk: Identifiable, Equatable, Sendable {
        /// home 相对路径，稳定唯一。
        public let id: String
        public let path: String
        public let isDirectory: Bool
        public let logicalBytes: UInt64?
        public let isPartial: Bool
        public let note: String?

        public init(
            id: String,
            path: String,
            isDirectory: Bool,
            logicalBytes: UInt64?,
            isPartial: Bool,
            note: String?
        ) {
            self.id = id
            self.path = path
            self.isDirectory = isDirectory
            self.logicalBytes = logicalBytes
            self.isPartial = isPartial
            self.note = note
        }
    }

    public struct VirtualMachine: Identifiable, Equatable, Sendable {
        /// home 相对 `.pvm` 路径，稳定唯一。
        public let id: String
        public let name: String
        public let path: String
        public let disks: [Disk]

        public init(id: String, name: String, path: String, disks: [Disk]) {
            self.id = id
            self.name = name
            self.path = path
            self.disks = disks
        }
    }

    public struct Report: Equatable, Sendable {
        public let vms: [VirtualMachine]
        public let incomplete: [String]

        public init(vms: [VirtualMachine], incomplete: [String]) {
            self.vms = vms
            self.incomplete = incomplete
        }
    }

    public static let note = "只读盘点默认 Parallels 目录中的 .pvm 与 .hdd 逻辑大小；未判定虚拟机关机状态、磁盘布局或空闲块，不调用 prl_disk_tool、不回收空间、不删除任何文件。"
    public static let limitations: [String] = [
        "仅检查 ~/Parallels 与 ~/Documents/Parallels 的直接 .pvm/.hdd；其他自定义位置未接入。",
        "未判定虚拟机关机状态、磁盘布局支持与空闲块，不执行回收。"
    ]

    private static let rootSpecs: [[String]] = [
        ["Parallels"],
        ["Documents", "Parallels"]
    ]
    private static let maxDepth = 32

    /// 生产入口：只读盘点当前用户 home 下的默认 Parallels 目录。
    public static func local(deadlineSeconds: Double = 4) -> Report {
        scan(root: FileManager.default.homeDirectoryForCurrentUser, deadlineSeconds: deadlineSeconds)
    }

    /// 测试注入入口：root 由调用方提供，不访问真实 HOME 或虚拟机。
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
        var vms: [VirtualMachine] = []
        var incomplete: [String] = []
        var stopped = false

        func appendNote(_ note: String) {
            guard incomplete.count < 32, !incomplete.contains(note) else { return }
            incomplete.append(note)
        }

        func consumeBudget() -> Bool {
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

        func measureDirectory(
            dirFD: Int32,
            relative: String
        ) -> (bytes: UInt64, partial: Bool, note: String?) {
            var bytes: UInt64 = 0
            var links = 0
            var special = 0
            var unreadableDirs = 0
            var unreadableEntries = 0
            var depthLimited = 0
            var limitHit = false
            var deadlineHit = false

            func walk(fd: Int32, depth: Int) {
                guard !limitHit, !deadlineHit else { return }
                if clock.systemUptime >= deadline {
                    deadlineHit = true
                    return
                }
                guard depth <= maxDepth else {
                    depthLimited += 1
                    return
                }
                let duplicated = dup(fd)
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
                        deadlineHit = true
                        return
                    }
                    errno = 0
                    guard let entry = readdir(stream) else {
                        if errno != 0 { unreadableDirs += 1 }
                        return
                    }
                    let name = PVMPath.entryName(entry)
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
                    let type = info.st_mode & S_IFMT
                    if type == S_IFLNK {
                        links += 1
                        continue
                    }
                    if type == S_IFREG {
                        let (sum, overflow) = bytes.addingReportingOverflow(UInt64(max(0, info.st_size)))
                        bytes = overflow ? UInt64.max : sum
                        continue
                    }
                    if type == S_IFDIR {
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
                        walk(fd: childFD, depth: depth + 1)
                        close(childFD)
                        if limitHit || deadlineHit { return }
                        continue
                    }
                    special += 1
                }
            }

            walk(fd: dirFD, depth: 0)
            let partial = links > 0 || special > 0 || unreadableDirs > 0 || unreadableEntries > 0
                || depthLimited > 0 || limitHit || deadlineHit
            var parts: [String] = []
            if links > 0 { parts.append("跳过 \(links) 个符号链接") }
            if special > 0 { parts.append("跳过 \(special) 个非常规文件") }
            if unreadableDirs > 0 { parts.append("\(unreadableDirs) 个目录不可读") }
            if unreadableEntries > 0 { parts.append("\(unreadableEntries) 个条目不可读") }
            if depthLimited > 0 { parts.append("超过目录深度上限") }
            if limitHit { parts.append("达到条目上限") }
            if deadlineHit {
                parts.append("超过时间预算")
                appendNote("超过时间预算（\(Int(budget)) 秒），已停止检查")
            }
            if limitHit {
                appendNote("达到条目上限（\(max(entryLimit, 0))），结果不完整")
            }
            return (bytes, partial, partial ? parts.joined(separator: "；") : nil)
        }

        for rootComponents in rootSpecs {
            if stopped { break }
            if clock.systemUptime >= deadline {
                appendNote("超过时间预算（\(Int(budget)) 秒），已停止检查")
                break
            }
            let rootRelative = rootComponents.joined(separator: "/")
            switch PVMPath.openDirectory(root: rootPath, components: rootComponents) {
            case .missing:
                continue
            case .notRealDirectory:
                appendNote("跳过符号链接或非目录：\(rootRelative)")
                continue
            case .unreadable:
                appendNote("无法读取目录：\(rootRelative)")
                continue
            case .opened(let fd):
                guard let stream = fdopendir(fd) else {
                    close(fd)
                    appendNote("无法读取目录：\(rootRelative)")
                    continue
                }
                let streamFD = Darwin.dirfd(stream)
                var pvmNames: [String] = []
                while true {
                    if clock.systemUptime >= deadline {
                        appendNote("超过时间预算（\(Int(budget)) 秒），已停止检查")
                        stopped = true
                        break
                    }
                    errno = 0
                    guard let entry = readdir(stream) else {
                        if errno != 0 { appendNote("读取目录失败：\(rootRelative)") }
                        break
                    }
                    let name = PVMPath.entryName(entry)
                    if name == "." || name == ".." { continue }
                    if remaining <= 0 {
                        appendNote("达到条目上限（\(max(entryLimit, 0))），结果不完整")
                        stopped = true
                        break
                    }
                    remaining -= 1
                    guard name.lowercased().hasSuffix(".pvm") else { continue }
                    var info = stat()
                    let statResult = name.withCString { fstatat(streamFD, $0, &info, AT_SYMLINK_NOFOLLOW) }
                    guard statResult == 0 else { continue }
                    if info.st_mode & S_IFMT == S_IFLNK {
                        appendNote("跳过符号链接：\(rootRelative)/\(name)")
                        continue
                    }
                    guard info.st_mode & S_IFMT == S_IFDIR else { continue }
                    pvmNames.append(name)
                }
                closedir(stream)

                for pvmName in pvmNames.sorted() {
                    if stopped { break }
                    let vmComponents = rootComponents + [pvmName]
                    let vmRelative = vmComponents.joined(separator: "/")
                    switch PVMPath.openDirectory(root: rootPath, components: vmComponents) {
                    case .missing, .notRealDirectory, .unreadable:
                        appendNote("无法读取虚拟机：\(vmRelative)")
                        continue
                    case .opened(let vmFD):
                        guard let vmStream = fdopendir(vmFD) else {
                            close(vmFD)
                            appendNote("无法读取虚拟机：\(vmRelative)")
                            continue
                        }
                        let vmStreamFD = Darwin.dirfd(vmStream)
                        var disks: [Disk] = []
                        while true {
                            if clock.systemUptime >= deadline {
                                appendNote("超过时间预算（\(Int(budget)) 秒），已停止检查")
                                stopped = true
                                break
                            }
                            errno = 0
                            guard let entry = readdir(vmStream) else {
                                if errno != 0 { appendNote("读取目录失败：\(vmRelative)") }
                                break
                            }
                            let name = PVMPath.entryName(entry)
                            if name == "." || name == ".." { continue }
                            guard name.lowercased().hasSuffix(".hdd") else { continue }
                            guard consumeBudget() else { break }
                            let diskRelative = vmRelative + "/" + name
                            var info = stat()
                            let statResult = name.withCString {
                                fstatat(vmStreamFD, $0, &info, AT_SYMLINK_NOFOLLOW)
                            }
                            guard statResult == 0 else { continue }
                            let type = info.st_mode & S_IFMT
                            if type == S_IFLNK {
                                appendNote("跳过符号链接：\(diskRelative)")
                                continue
                            }
                            if type == S_IFREG {
                                disks.append(Disk(
                                    id: diskRelative,
                                    path: diskRelative,
                                    isDirectory: false,
                                    logicalBytes: UInt64(max(0, info.st_size)),
                                    isPartial: false,
                                    note: nil
                                ))
                                continue
                            }
                            guard type == S_IFDIR else { continue }
                            let childFD = name.withCString {
                                openat(vmStreamFD, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
                            }
                            guard childFD >= 0 else {
                                disks.append(Disk(
                                    id: diskRelative,
                                    path: diskRelative,
                                    isDirectory: true,
                                    logicalBytes: nil,
                                    isPartial: true,
                                    note: "无法读取虚拟磁盘目录"
                                ))
                                continue
                            }
                            let measured = measureDirectory(dirFD: childFD, relative: diskRelative)
                            close(childFD)
                            disks.append(Disk(
                                id: diskRelative,
                                path: diskRelative,
                                isDirectory: true,
                                logicalBytes: measured.bytes,
                                isPartial: measured.partial,
                                note: measured.note
                            ))
                        }
                        closedir(vmStream)
                        let sortedDisks = disks.sorted { $0.path < $1.path }
                        vms.append(VirtualMachine(
                            id: vmRelative,
                            name: pvmName,
                            path: vmRelative,
                            disks: sortedDisks
                        ))
                    }
                }
            }
        }

        let sortedVMs = vms.sorted { $0.path < $1.path }
        return Report(vms: sortedVMs, incomplete: incomplete)
    }
}

private enum PVMPath {
    enum DirectoryOpen {
        case missing
        case notRealDirectory(String)
        case unreadable(String)
        case opened(Int32)
    }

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
