import Foundation

/// The process list from Go status, in the order supplied by Go.
/// New payloads publish the full read-only list in `processes`; older payloads
/// keep the five-row `top_processes` ranking as a fallback. The order is CPU
/// descending, then memory percent descending, then PID ascending. This is
/// still neither an app aggregate nor a guaranteed inventory of every process.
public struct ProcessRanking: Sendable {
    /// The stop section stays bounded to the leading rows so a full process
    /// list does not turn into hundreds of destructive controls.
    package static let stopDisplayLimit = 5
    // A decoded ranking is one observation, even if a later one reuses its PIDs.
    let originScopeID = UUID()

    public enum Freshness: Sendable, Equatable {
        case fresh, stale, unknown
    }

    public struct Row: Sendable, Equatable {
        public let pid: Int
        let parentPID: Int?
        /// Executable name from the primary collector, when its origin is known.
        public let name: String?
        /// Process `ps %CPU`, where one saturated core is 100%.
        public let cpuPercent: Double?
        /// Process `ps %MEM`, as a share of physical memory.
        public let memoryPercent: Double?
        /// Resident set size in bytes; older CLI responses may omit it.
        public let residentMemoryBytes: UInt64?

        private enum CodingKeys: String, CodingKey { case pid, ppid, name, cpu, memory, memory_bytes }

        fileprivate init?(from decoder: any Decoder, parentsComplete: Bool) {
            guard let fields = try? decoder.container(keyedBy: CodingKeys.self),
                  let pid = try? fields.decode(Int32.self, forKey: .pid), pid > 0 else { return nil }
            self.pid = Int(pid)

            // Go's ps aux fallback sets all PPIDs to zero and derives `name`
            // from argv. A positive PPID proves this row came from `comm`.
            // A complete parent summary also proves it for rows with PPID 0.
            let rawParentPID = try? fields.decode(Int32.self, forKey: .ppid)
            let hasCommName = parentsComplete || (rawParentPID ?? 0) > 0
            parentPID = rawParentPID.flatMap { $0 >= 0 && hasCommName ? Int($0) : nil }
            if hasCommName, let label = try? fields.decode(String.self, forKey: .name),
               !label.contains("/"), !label.contains("\\"),
               label.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil {
                let trimmed = label.trimmingCharacters(in: .whitespaces)
                name = trimmed.isEmpty ? nil : trimmed
            } else {
                name = nil
            }

            cpuPercent = Self.percent(try? fields.decode(Double.self, forKey: .cpu))
            memoryPercent = Self.percent(try? fields.decode(Double.self, forKey: .memory), maximum: 100)
            residentMemoryBytes = try? fields.decode(UInt64.self, forKey: .memory_bytes)
        }

        private static func percent(_ value: Double?, maximum: Double = .infinity) -> Double? {
            guard let value, value.isFinite, value >= 0, value <= maximum else { return nil }
            return value
        }
    }

    /// `nil` means no usable list was supplied, including `null` (which Go also
    /// uses for an empty sample). `[]` means an explicit empty array.
    public let rows: [Row]?
    /// Start time of the process collection round, independent of the outer status timestamp.
    public let collectedAt: Date?
    /// Go's explicit marker, independent of the timestamp. `.fresh` means the
    /// sample was not reused for that snapshot; it does not verify its age or time.
    public let freshness: Freshness

    /// Case-insensitive name substring or exact decimal PID, within this list only.
    /// Filtering keeps the CLI order and preserves the unavailable-list state.
    public func rows(matching query: String) -> [Row]? {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return rows }
        return rows?.filter { row in
            String(row.pid) == term || row.name?.localizedCaseInsensitiveContains(term) == true
        }
    }

    private enum CodingKeys: String, CodingKey {
        case top_processes, processes, process_collected_at, process_stale, zombie_parents_complete
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let parentsComplete = (try? fields.decode(Bool.self, forKey: .zombie_parents_complete)) == true
        // Prefer the full list when present; fall back to the legacy ranking
        // instead of mixing two observations from the same snapshot.
        if let full = Self.decodeRows(fields, key: .processes, parentsComplete: parentsComplete) {
            rows = full
        } else {
            rows = Self.decodeRows(fields, key: .top_processes, parentsComplete: parentsComplete)
        }
        collectedAt = Self.decodeTime(try? fields.decode(String.self, forKey: .process_collected_at))
        switch try? fields.decode(Bool.self, forKey: .process_stale) {
        case true?: freshness = .stale
        case false?: freshness = .fresh
        case nil: freshness = .unknown
        }
    }

    private static func decodeRows(
        _ fields: KeyedDecodingContainer<CodingKeys>, key: CodingKeys, parentsComplete: Bool
    ) -> [Row]? {
        guard var list = try? fields.nestedUnkeyedContainer(forKey: key) else { return nil }
        if list.isAtEnd { return [] }
        var decoded: [Row] = []
        // Consume one element even when it is not a process object.
        while !list.isAtEnd, let element = try? list.superDecoder() {
            if let row = Row(from: element, parentsComplete: parentsComplete) { decoded.append(row) }
        }
        return decoded.isEmpty ? nil : decoded
    }

    private static func decodeTime(_ value: String?) -> Date? {
        // Go time.Time writes RFC3339 with zero to nine fractional digits.
        let rfc3339 = /([0-9]{4})-([0-9]{2})-([0-9]{2})T(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](?:\.[0-9]{1,9})?(?:Z|[+-](?:[01][0-9]|2[0-3]):[0-5][0-9])/
        guard let value, let match = value.wholeMatch(of: rfc3339) else { return nil }
        // ISO8601FormatStyle can roll an impossible day into the next month.
        let day = DateComponents(timeZone: TimeZone(secondsFromGMT: 0),
                                 year: Int(match.1), month: Int(match.2), day: Int(match.3))
        guard day.isValidDate(in: Calendar(identifier: .gregorian)) else { return nil }
        let format = Date.ISO8601FormatStyle(timeZoneSeparator: .colon, includingFractionalSeconds: value.contains("."))
        return try? format.parse(value)
    }
}
