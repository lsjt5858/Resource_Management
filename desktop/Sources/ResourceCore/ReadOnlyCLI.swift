import Foundation

public struct Snapshot: Decodable, Sendable {
    public struct CPU: Decodable, Sendable {
        public let usage: Double?
        public let logical_cpu: Int?
        public let per_core: [Double]?
        // True marks a fallback array. False does not certify the sample; nil means no marker.
        public let per_core_estimated: Bool?
        // Go's physical count can fall back to the runtime CPU count.
        public let core_count: Int?
        // Go's P/E keys count logical CPUs in perflevel0 and perflevel1.
        // They are a pair of totals and say nothing about the order of per_core.
        public let p_core_count, e_core_count: Int?
        // Load averages over 1/5/15 minutes. Nil when the snapshot omits the field,
        // carries a non-finite or negative value. An all-zero triple is kept as nil:
        // Go leaves the zero value when both the native sampler and the uptime
        // fallback fail, so 0/0/0 cannot be presented as a verified idle sample.
        public let load1, load5, load15: Double?

        private enum CodingKeys: String, CodingKey {
            case usage, logical_cpu, per_core, per_core_estimated, core_count, p_core_count, e_core_count
            case load1, load5, load15
        }

        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            usage = try values.decodeIfPresent(Double.self, forKey: .usage)
            logical_cpu = try values.decodeIfPresent(Int.self, forKey: .logical_cpu)
            per_core = try values.decodeIfPresent([Double].self, forKey: .per_core)
            per_core_estimated = try? values.decodeIfPresent(Bool.self, forKey: .per_core_estimated)

            func verifiedLoad(_ key: CodingKeys) -> Double? {
                guard let load = try? values.decodeIfPresent(Double.self, forKey: key),
                      load.isFinite, load >= 0 else { return nil }
                return load
            }
            let rawLoad1 = verifiedLoad(.load1)
            let rawLoad5 = verifiedLoad(.load5)
            let rawLoad15 = verifiedLoad(.load15)
            if rawLoad1 == 0 && rawLoad5 == 0 && rawLoad15 == 0 {
                // Failed-probe placeholder is indistinguishable from a truly idle
                // machine; do not claim idle from an all-zero triple.
                load1 = nil
                load5 = nil
                load15 = nil
            } else {
                load1 = rawLoad1
                load5 = rawLoad5
                load15 = rawLoad15
            }

            func positiveCount(_ key: CodingKeys) -> Int? {
                guard let count = try? values.decode(Int.self, forKey: key), count > 0 else { return nil }
                return count
            }
            let physical = positiveCount(.core_count)
            let contradictsLogical = if let physical, let logical = logical_cpu, logical > 0 {
                physical > logical
            } else {
                false
            }
            core_count = contradictsLogical ? nil : physical

            // Compare by subtraction to avoid overflow on invalid input.
            if !contradictsLogical, let logical = logical_cpu,
               let p = positiveCount(.p_core_count), let e = positiveCount(.e_core_count),
               p < logical, e == logical - p {
                p_core_count = p
                e_core_count = e
            } else {
                p_core_count = nil
                e_core_count = nil
            }
        }
    }
    public struct Memory: Decodable, Sendable {
        public let total, used, available: UInt64?
        public let used_percent: Double?
        public let swap_used, swap_total: UInt64?
        public let swap_available: Bool?
        public let pressure: String?
        public let compressed_bytes: UInt64?
        public let compression_status: String?
        public let wired_bytes, app_estimate_bytes: UInt64?

        private enum CodingKeys: String, CodingKey {
            case total, used, available, used_percent, swap_used, swap_total, swap_available
            case pressure, compressed_bytes, compression_status, wired_bytes, app_estimate_bytes
        }

        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            // A bad optional count is not evidence against independent pressure,
            // compression, swap, or accessory readings in the same snapshot.
            total = try? values.decodeIfPresent(UInt64.self, forKey: .total)
            used = try? values.decodeIfPresent(UInt64.self, forKey: .used)
            available = try? values.decodeIfPresent(UInt64.self, forKey: .available)
            if let percent = try? values.decode(Double.self, forKey: .used_percent),
               percent.isFinite, (0...100).contains(percent) { used_percent = percent }
            else { used_percent = nil }
            swap_used = try? values.decodeIfPresent(UInt64.self, forKey: .swap_used)
            swap_total = try? values.decodeIfPresent(UInt64.self, forKey: .swap_total)
            swap_available = try? values.decodeIfPresent(Bool.self, forKey: .swap_available)
            pressure = try? values.decodeIfPresent(String.self, forKey: .pressure)
            compressed_bytes = try? values.decodeIfPresent(UInt64.self, forKey: .compressed_bytes)
            compression_status = try? values.decodeIfPresent(String.self, forKey: .compression_status)
            func verifiedBytes(_ key: CodingKeys) -> UInt64? {
                guard let total = try? values.decode(UInt64.self, forKey: .total), total > 0,
                      let bytes = try? values.decode(UInt64.self, forKey: key), bytes <= total else { return nil }
                return bytes
            }
            wired_bytes = verifiedBytes(.wired_bytes)
            app_estimate_bytes = verifiedBytes(.app_estimate_bytes)
        }
    }
    public struct Disk: Decodable, Sendable {
        public let mount, device: String
        public let used, total: UInt64
        public let used_percent: Double?
        /// Finder/APFS reclaimable purgeable bytes. Absent or 0 is unverified and
        /// decoded as nil; a value larger than the remaining free space is a
        /// contradictory measurement and is also rejected. The value is
        /// informational only and is never added into used or free totals.
        public let purgeable: UInt64?

        private enum CodingKeys: String, CodingKey {
            case mount, device, used, total, used_percent, purgeable
        }

        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            mount = try values.decode(String.self, forKey: .mount)
            device = try values.decode(String.self, forKey: .device)
            used = try values.decode(UInt64.self, forKey: .used)
            total = try values.decode(UInt64.self, forKey: .total)
            used_percent = try? values.decodeIfPresent(Double.self, forKey: .used_percent)
            let reported: UInt64? = (try? values.decodeIfPresent(UInt64.self, forKey: .purgeable)).flatMap { $0 }
            let free = total >= used ? total - used : 0
            if let reported, reported > 0, reported <= free {
                purgeable = reported
            } else {
                purgeable = nil
            }
        }
    }

    /// Aggregate disk read/write rates (MiB/s) from the top-level `disk_io` segment.
    /// A rate of 0 carries no evidence: it can be a first sample without a baseline,
    /// a counter reset, or a missing probe, so it is decoded as nil instead of "idle".
    public struct DiskIO: Decodable, Sendable, Equatable {
        public let readRateMBs: Double?
        public let writeRateMBs: Double?

        private enum CodingKeys: String, CodingKey {
            case readRate = "read_rate", writeRate = "write_rate"
        }

        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            readRateMBs = Self.positive(try? values.decodeIfPresent(Double.self, forKey: .readRate))
            writeRateMBs = Self.positive(try? values.decodeIfPresent(Double.self, forKey: .writeRate))
        }

        private static func positive(_ optional: Double?) -> Double? {
            guard let value = optional, value.isFinite, value > 0 else { return nil }
            return value
        }
    }

    public let cpu: CPU?
    public let memory: Memory?
    public let disks: [Disk]?
    public let diskIO: DiskIO?
    public let health_score: Double?
    public let health_score_msg: String?
    public let health_explanation: HealthExplanation?
    public let collected_at: String?
    public let processRanking: ProcessRanking
    public let bluetooth: [BluetoothAccessory]?
    public let batteryEvidence: BatteryEvidence
    public let networkDetail: NetworkDetail
    public let thermalEvidence: ThermalEvidence

    public var doctorPreview: String { DoctorPreview.text(for: self) }

    private enum CodingKeys: String, CodingKey { case cpu, memory, disks, disk_io, health_score, health_score_msg, health_explanation, collected_at, bluetooth }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        cpu = try values.decodeIfPresent(CPU.self, forKey: .cpu)
        memory = try? values.decodeIfPresent(Memory.self, forKey: .memory)
        // Discard the disk section as a unit: skipping bad rows could conceal
        // a conflicting second root. Independent accessory alerts remain usable.
        disks = try? values.decodeIfPresent([Disk].self, forKey: .disks)
        diskIO = try? values.decodeIfPresent(DiskIO.self, forKey: .disk_io)
        health_score = try values.decodeIfPresent(Double.self, forKey: .health_score)
        health_score_msg = try? values.decodeIfPresent(String.self, forKey: .health_score_msg)
        health_explanation = try? values.decodeIfPresent(HealthExplanation.self, forKey: .health_explanation)
        collected_at = try values.decodeIfPresent(String.self, forKey: .collected_at)
        processRanking = try ProcessRanking(from: decoder)
        bluetooth = (try? values.nestedUnkeyedContainer(forKey: .bluetooth))
            .flatMap(BluetoothAccessory.decodeList)
        batteryEvidence = try BatteryEvidence(from: decoder)
        networkDetail = try NetworkDetail(from: decoder)
        thermalEvidence = try ThermalEvidence(from: decoder)
    }

    public var healthBreakdown: HealthBreakdown {
        let score = health_score.flatMap(Int.init(exactly:))
        // Don't pair an explanation from a different score/message with this snapshot.
        let explanation = health_explanation.flatMap { details in
            details.score == score && score != nil && details.message == health_score_msg ? details : nil
        }
        return HealthExplainer.breakdown(HealthSnapshot(health_score: score, health_score_msg: health_score_msg, health_explanation: explanation))
    }
}

public struct DiskReport: Decodable, Sendable {
    public struct Entry: Decodable, Sendable, Identifiable {
        public var id: String { path }
        public let name, path, scan_status: String
        public let size: Int64
        public let is_dir: Bool
        public let modified_at: String?

        private enum CodingKeys: String, CodingKey { case name, path, scan_status, size, is_dir, modified_at }

        public init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            name = try fields.decode(String.self, forKey: .name)
            path = try fields.decode(String.self, forKey: .path)
            scan_status = try fields.decode(String.self, forKey: .scan_status)
            size = try fields.decode(Int64.self, forKey: .size)
            is_dir = try fields.decode(Bool.self, forKey: .is_dir)
            // Optional metadata must not hide an otherwise valid directory row.
            modified_at = try? fields.decodeIfPresent(String.self, forKey: .modified_at)
        }
    }
    // The Go CLI intentionally uses a smaller schema for this list.
    public struct LargeFile: Decodable, Sendable, Identifiable {
        public var id: String { path }
        public let name, path: String
        public let size: Int64
        public let last_access: String?
        public let modified_at: String?

        private enum CodingKeys: String, CodingKey {
            case name, path, size, last_access, modified_at
        }

        public init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            name = try fields.decode(String.self, forKey: .name)
            path = try fields.decode(String.self, forKey: .path)
            size = try fields.decode(Int64.self, forKey: .size)
            // Optional metadata must not hide an otherwise valid large-file row.
            last_access = try? fields.decodeIfPresent(String.self, forKey: .last_access)
            modified_at = try? fields.decodeIfPresent(String.self, forKey: .modified_at)
        }
    }
    public let path, scan_status: String
    public let total_size: Int64
    // Go omits total_files for an empty scan.
    public let total_files: Int64?
    public let entries: [Entry]?
    public let large_files: [LargeFile]?
    public let overview: Bool?

    private enum CodingKeys: String, CodingKey {
        case path, scan_status, total_size, total_files, entries, large_files, overview
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        path = try fields.decode(String.self, forKey: .path)
        scan_status = try fields.decode(String.self, forKey: .scan_status)
        total_size = try fields.decode(Int64.self, forKey: .total_size)
        total_files = try fields.decodeIfPresent(Int64.self, forKey: .total_files)
        entries = try fields.decodeIfPresent([Entry].self, forKey: .entries)
        large_files = try fields.decodeIfPresent([LargeFile].self, forKey: .large_files)
        overview = try? fields.decodeIfPresent(Bool.self, forKey: .overview)
    }

    public var rankedLargeFiles: [LargeFile] {
        (large_files ?? []).sorted { $0.size == $1.size ? $0.path < $1.path : $0.size > $1.size }
    }

    public func revealURL(for path: String) -> URL? {
        guard path.hasPrefix("/") else { return nil }
        let directory = URL(fileURLWithPath: self.path).resolvingSymlinksInPath().standardizedFileURL
        let target = URL(fileURLWithPath: path).standardizedFileURL
        let resolved = target.resolvingSymlinksInPath().standardizedFileURL
        let prefix = directory.path == "/" ? "/" : directory.path + "/"
        guard resolved.path.hasPrefix(prefix), resolved.path != directory.path,
              FileManager.default.fileExists(atPath: resolved.path) else { return nil }
        return resolved
    }

    /// 复核一个可作为只读命令目标的目录：必须是本次报告列出的目录条目，
    /// 原始路径不是符号链接，解析后仍在扫描范围内且是磁盘上的目录。
    /// 返回解析后的 URL；条目缺失、已被文件/符号链接换掉或越界时返回 nil。
    public func verifiedDirectoryURL(for path: String) -> URL? {
        guard entries?.contains(where: { $0.is_dir && $0.path == path }) == true else { return nil }
        let original = URL(fileURLWithPath: path)
        let linkValues = try? original.resourceValues(forKeys: [.isSymbolicLinkKey])
        guard linkValues?.isSymbolicLink == false,
              (try? URL(fileURLWithPath: self.path).resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else { return nil }
        guard let resolved = revealURL(for: path) else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        return resolved
    }
}

/// 清单可选元数据字段的解码状态。
///
/// - `.unknown`：字段缺失、null 或空串，生产者未给出有效取值；
/// - `.invalid`：字段出现但类型错误（行仍保留，标记为部分坏行）；
/// - `.value(String)`：有效文本原样保留；坏容量文本不折算成 0 或 “N/A”。
public enum AppField: Equatable, Sendable {
    case unknown
    case invalid
    case value(String)

    /// 有效文本；未知 / 错类型返回 nil，由调用方显式呈现“未知”。
    public var text: String? {
        guard case .value(let value) = self else { return nil }
        return value
    }

    public var isInvalid: Bool { self == .invalid }
}

public struct InstalledApp: Decodable, Sendable, Identifiable, Equatable {
    // 稳定身份键 = 清单直出的绝对路径。生产者按扫描到的 app_path 逐行输出，
    // 符号链接别名在扫描层去重到目标；同一安装刷新后路径不变。bundle_id 可能
    // 兜底 unknown，uninstall_name 是 cask token / 显示名（可变、可本地化、可
    // 截断），都不作为稳定身份。
    public var id: String { path }

    /// 必需锚点：name/path 缺失、null、类型错误、空串或非法 path 时整行判坏。
    public let name: String
    public let path: String
    public let bundle_id: AppField
    public let source: AppField
    public let uninstall_name: AppField
    public let size: AppField
    /// 至少一个可选元数据字段类型错误；行本身有效保留。
    public let partial: Bool

    private enum CodingKeys: String, CodingKey {
        case name, bundle_id, source, uninstall_name, path, size
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard let name = try? fields.decode(String.self, forKey: .name), !name.isEmpty else {
            throw CLIError.invalidJSON
        }
        guard let path = try? fields.decode(String.self, forKey: .path),
              !path.isEmpty, path.hasPrefix("/"), !path.utf8.contains(0) else {
            throw CLIError.invalidJSON
        }
        self.name = name
        self.path = path
        let bundle = Self.optionalField(fields, .bundle_id)
        let source = Self.optionalField(fields, .source)
        let uninstall = Self.optionalField(fields, .uninstall_name)
        let size = Self.optionalField(fields, .size)
        bundle_id = bundle.0
        self.source = source.0
        uninstall_name = uninstall.0
        self.size = size.0
        partial = [bundle, source, uninstall, size].contains { $0.1 }
    }

    private static func optionalField(
        _ fields: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys
    ) -> (AppField, Bool) {
        guard fields.contains(key) else { return (.unknown, false) }
        if (try? fields.decodeNil(forKey: key)) ?? false { return (.unknown, false) }
        if let text = try? fields.decode(String.self, forKey: key) {
            return (text.isEmpty ? .unknown : .value(text), false)
        }
        return (.invalid, true)
    }
}

/// 解码后的应用清单：保留结构上可解析的条目，并统计无法解析而被跳过的坏行数。
///
/// - `apps`：解码成功的条目；可选元数据错类型的行保留并在 `partial` 标记。
/// - `droppedRows`：整条锚点无效 / 结构崩坏（非对象、缺 name/path、空或非法 path）的条目数。
/// - `partialRows`：保留条目里至少一个可选字段类型错误的行数。
public struct AppInventory: Decodable, Sendable, Equatable {
    public let apps: [InstalledApp]
    public let droppedRows: Int
    public let partialRows: Int

    public init(apps: [InstalledApp], droppedRows: Int, partialRows: Int? = nil) {
        self.apps = apps
        self.droppedRows = droppedRows
        self.partialRows = partialRows ?? apps.filter(\.partial).count
    }

    public init(from decoder: any Decoder) throws {
        var rows = try decoder.unkeyedContainer()
        var kept: [InstalledApp] = []
        var dropped = 0
        while !rows.isAtEnd {
            // superDecoder 先取出当前元素并推进容器位置；行解码失败只丢弃该元素，
            // 不会回退读取下一行造成行列错位，也不为无关深嵌套字段物化保留树。
            let rowDecoder = try rows.superDecoder()
            do {
                kept.append(try InstalledApp(from: rowDecoder))
            } catch {
                dropped += 1
            }
        }
        apps = kept
        droppedRows = dropped
        partialRows = kept.filter(\.partial).count
    }
}

public enum ReadRequest: Sendable {
    case status, directory(URL), applications

    // filepath.Abs on the Go side collapses '..' lexically, even after a symlink.
    // Reject that ambiguous spelling rather than checking one directory and scanning another.
    // Keep original component bytes: no realpath, case folding or Unicode normalization.
    static func selectedDirectory(_ url: URL) throws -> Self {
        try .directory(normalizedDirectoryURL(url))
    }

    fileprivate static func normalizedDirectoryURL(_ url: URL) throws -> URL {
        guard url.isFileURL, url.baseURL == nil,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.host == nil || parts.host == "" || parts.host?.lowercased() == "localhost",
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.query == nil, parts.fragment == nil,
              parts.percentEncodedPath.hasPrefix("/"),
              !parts.percentEncodedPath.lowercased().contains("%2f"),
              let path = parts.percentEncodedPath.removingPercentEncoding,
              !path.utf8.contains(0) else { throw CLIError.invalidDirectory }
        let components = path.utf8.split(separator: 47)
        guard !components.contains(where: { $0.elementsEqual([46, 46]) }) else { throw CLIError.invalidDirectory }
        let spelling = "/" + components.filter { !$0.elementsEqual([46]) }
            .map { String(decoding: $0, as: UTF8.self) }.joined(separator: "/")
        // fileURLWithPath can decompose Unicode on macOS; keep the URL representation instead.
        parts.path = spelling
        guard let normalized = parts.url else { throw CLIError.invalidDirectory }
        return normalized
    }

    var invocation: (file: String, arguments: [String], seconds: Double) {
        switch self {
        case .status: ("bin/status-go", ["--json"], 35)
        case .directory(let url): ("bin/analyze-go", ["--json", "--", url.path], 90)
        case .applications: ("mole", ["uninstall", "--list"], 120)
        }
    }
}

public enum CLIError: LocalizedError, Sendable {
    case noCheckout, missing(String), invalidDirectory, timeout, tooLarge, failed(Int32), invalidJSON
    public var errorDescription: String? {
        switch self {
        case .noCheckout: "找不到项目中的 CLI。请从当前项目构建并运行桌面端。"
        case .missing(let file): "缺少可执行文件：\(file)。请先在项目根目录构建 CLI。"
        case .invalidDirectory: "所选目录不存在、不可访问，或不是本地文件目录。"
        case .timeout: "读取超时。可缩小扫描范围或稍后重试。"
        case .tooLarge: "返回数据超过安全上限，请缩小扫描范围。"
        case .failed(let code): "读取失败（退出码 \(code)）。没有执行修改，请检查访问权限或 CLI 状态。"
        case .invalidJSON: "CLI 返回了无法识别的数据，请确认使用项目固定的 CLI 版本。"
        }
    }
}

public struct ReadOnlyCLI: Sendable {
    public let root: URL
    public init(root: URL) { self.root = root.standardizedFileURL }

    public static func locate() throws -> Self {
        let env = ProcessInfo.processInfo.environment
        var seeds = [URL(fileURLWithPath: FileManager.default.currentDirectoryPath)]
        if let executable = Bundle.main.executableURL { seeds.append(executable.resolvingSymlinksInPath().deletingLastPathComponent()) }
        if let root = env["RESOURCE_MANAGEMENT_ROOT"], root.hasPrefix("/") { seeds.insert(URL(fileURLWithPath: root), at: 0) }
        for seed in seeds {
            var folder = seed.standardizedFileURL
            for _ in 0..<12 {
                if FileManager.default.isExecutableFile(atPath: folder.appendingPathComponent("mole").path),
                   FileManager.default.fileExists(atPath: folder.appendingPathComponent("desktop/Package.swift").path) {
                    return Self(root: folder)
                }
                let parent = folder.deletingLastPathComponent()
                if parent.path == folder.path { break }
                folder = parent
            }
        }
        throw CLIError.noCheckout
    }

    public func status() async throws -> Snapshot { try await decode(.status) }
    /// The exact path spelling handed to Analyze, including the lexical normalization
    /// shared with the report reader. History never compares a different spelling.
    public static func selectedDirectoryPath(_ url: URL) throws -> String {
        try ReadRequest.normalizedDirectoryURL(url).path
    }
    public func analyze(_ url: URL) async throws -> DiskReport { try await decode(ReadRequest.selectedDirectory(url)) }
    public func applications() async throws -> AppInventory { try await decode(.applications) }

    private func decode<T: Decodable & Sendable>(_ request: ReadRequest) async throws -> T {
        try Self.decodePayload(T.self, from: await run(request))
    }

    // Cancellation may arrive after the worker exits or while JSON is decoded.
    // An obsolete response must not be delivered as either a value or an invalid-JSON error.
    static func decodePayload<T: Decodable & Sendable>(_ type: T.Type, from data: Data) throws -> T {
        try Task.checkCancellation()
        let decoded: T
        do { decoded = try JSONDecoder().decode(type, from: data) }
        catch {
            try Task.checkCancellation()
            throw CLIError.invalidJSON
        }
        try Task.checkCancellation()
        return decoded
    }

    private static let baseEnvironment = ["MO_NO_OPLOG=1", "MOLE_TEST_NO_AUTH=1", "HOMEBREW_NO_AUTO_UPDATE=1"]

    /// F183 · Read-only per-user discovery roots injected only for the
    /// applications channel. The child HOME stays the scratch directory
    /// BoundedReadCommand provisions; these entries name only existing
    /// discovery roots under the real user home, so caches, configuration and
    /// write paths do not migrate there.
    static func applicationDiscoveryEnvironment(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String] {
        let fm = FileManager.default
        let roots: [(key: String, component: String)] = [
            ("MOLE_UNINSTALL_USER_APPS_DIR", "Applications"),
            ("MOLE_UNINSTALL_USER_INPUT_METHODS_DIR", "Library/Input Methods"),
            ("MOLE_UNINSTALL_PLAYCOVER_APPS_DIR", "Library/Containers/io.playcover.PlayCover/Applications"),
        ]
        return roots.compactMap { entry in
            let url = home.appendingPathComponent(entry.component, isDirectory: true)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
            return "\(entry.key)=\(url.path)"
        }
    }

    static func childEnvironment(for request: ReadRequest, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String] {
        var environment = baseEnvironment
        if case .applications = request {
            environment += applicationDiscoveryEnvironment(home: home)
        }
        return environment
    }

    @concurrent private func run(_ request: ReadRequest) async throws -> Data {
        try Task.checkCancellation()
        if case .directory(let url) = request {
            var directory: ObjCBool = false
            guard url.isFileURL, FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue else { throw CLIError.invalidDirectory }
        }
        let cmd = request.invocation
        let file = root.appendingPathComponent(cmd.file)
        guard FileManager.default.isExecutableFile(atPath: file.path) else { throw CLIError.missing(cmd.file) }
        let result = try await BoundedReadCommand.run(
            file, arguments: cmd.arguments, timeout: cmd.seconds,
            environment: Self.childEnvironment(for: request)
        )
        guard result.status == 0 else { throw CLIError.failed(result.status) }
        return result.stdout
    }
}
