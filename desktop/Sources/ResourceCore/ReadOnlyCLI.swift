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

        private enum CodingKeys: String, CodingKey {
            case usage, logical_cpu, per_core, per_core_estimated, core_count, p_core_count, e_core_count
        }

        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            usage = try values.decodeIfPresent(Double.self, forKey: .usage)
            logical_cpu = try values.decodeIfPresent(Int.self, forKey: .logical_cpu)
            per_core = try values.decodeIfPresent([Double].self, forKey: .per_core)
            per_core_estimated = try? values.decodeIfPresent(Bool.self, forKey: .per_core_estimated)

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

        private enum CodingKeys: String, CodingKey { case total, used, available, used_percent, swap_used, swap_total, swap_available, pressure, compressed_bytes, compression_status }

        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            total = try values.decodeIfPresent(UInt64.self, forKey: .total)
            used = try values.decodeIfPresent(UInt64.self, forKey: .used)
            available = try values.decodeIfPresent(UInt64.self, forKey: .available)
            used_percent = try values.decodeIfPresent(Double.self, forKey: .used_percent)
            swap_used = try? values.decodeIfPresent(UInt64.self, forKey: .swap_used)
            swap_total = try? values.decodeIfPresent(UInt64.self, forKey: .swap_total)
            swap_available = try? values.decodeIfPresent(Bool.self, forKey: .swap_available)
            pressure = try? values.decodeIfPresent(String.self, forKey: .pressure)
            compressed_bytes = try? values.decodeIfPresent(UInt64.self, forKey: .compressed_bytes)
            compression_status = try? values.decodeIfPresent(String.self, forKey: .compression_status)
        }
    }
    public struct Disk: Decodable, Sendable { public let mount, device: String; public let used, total: UInt64; public let used_percent: Double? }
    public let cpu: CPU?
    public let memory: Memory?
    public let disks: [Disk]?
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

    private enum CodingKeys: String, CodingKey { case cpu, memory, disks, health_score, health_score_msg, health_explanation, collected_at, bluetooth }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        cpu = try values.decodeIfPresent(CPU.self, forKey: .cpu)
        memory = try values.decodeIfPresent(Memory.self, forKey: .memory)
        disks = try values.decodeIfPresent([Disk].self, forKey: .disks)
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
}

public struct InstalledApp: Decodable, Sendable, Identifiable {
    public var id: String { path }
    public let name, bundle_id, source, uninstall_name, path, size: String
}

public enum ReadRequest: Sendable {
    case status, directory(URL), applications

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
    public func analyze(_ url: URL) async throws -> DiskReport { try await decode(.directory(url)) }
    public func applications() async throws -> [InstalledApp] { try await decode(.applications) }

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
            environment: ["MO_NO_OPLOG=1", "MOLE_TEST_NO_AUTH=1", "HOMEBREW_NO_AUTO_UPDATE=1"]
        )
        guard result.status == 0 else { throw CLIError.failed(result.status) }
        return result.stdout
    }
}
