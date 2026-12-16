import Foundation

/// Rules hide candidates; they do not authorize filesystem access or removal.
public struct CandidateExclusions: Codable, Equatable, Sendable {
    public private(set) var paths: [String] = []
    public private(set) var categories: Set<CandidateScan.Category> = []

    public init() {}

    public mutating func addPath(_ path: String) throws {
        guard let normalized = Self.normalizedPath(path) else { throw PathError.invalid }
        if !paths.contains(normalized) { paths.append(normalized) }
    }

    public mutating func removePath(_ path: String) {
        guard let normalized = Self.normalizedPath(path) else { return }
        paths.removeAll { $0 == normalized }
    }

    public mutating func setCategory(_ category: CandidateScan.Category, excluded: Bool) {
        if excluded { categories.insert(category) } else { categories.remove(category) }
    }

    public func excludes(_ url: URL, category: CandidateScan.Category) -> Bool {
        guard url.isFileURL else { return false }
        if categories.contains(category) { return true }
        guard !paths.isEmpty, let components = Self.normalizedComponents(url.path) else { return false }
        return paths.contains { components.starts(with: Self.splitPath($0)) }
    }

    /// Candidate-level decision for the scanner and the review list. In addition to
    /// the ancestor/self match kept by `excludes(_:category:)`, a path rule also
    /// excludes the candidate when the named path sits inside it: review targets
    /// whole items, so a nested rule conservatively removes the whole candidate.
    /// Matching is lexical, so a preset path that does not exist on disk still
    /// excludes the candidate.
    func excludesCandidate(_ url: URL, category: CandidateScan.Category) -> Bool {
        guard url.isFileURL else { return false }
        return categories.contains(category) || overlapsProtectedPath(url)
    }

    func overlapsProtectedPath(_ url: URL) -> Bool {
        guard url.isFileURL, !paths.isEmpty, let components = Self.normalizedComponents(url.path) else { return false }
        return paths.contains { rule in
            guard let ruleComponents = Self.normalizedComponents(rule) else { return false }
            return components.starts(with: ruleComponents) || ruleComponents.starts(with: components)
        }
    }

    private static let schemaVersion = 1

    // Accept any key here so the decoder exposes unknown fields instead of ignoring them.
    private struct StorageKey: CodingKey {
        static let schemaVersion = Self(stringValue: "schemaVersion")
        static let paths = Self(stringValue: "paths")
        static let categories = Self(stringValue: "categories")
        static let known = [schemaVersion.stringValue, paths.stringValue, categories.stringValue]

        let stringValue: String
        var intValue: Int? { nil }

        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: StorageKey.self)
        if let key = values.allKeys.first(where: { !StorageKey.known.contains($0.stringValue) }) {
            throw DecodingError.dataCorruptedError(forKey: key, in: values, debugDescription: "Unknown exclusion field")
        }
        // Unversioned data from the initial implementation has the same rule fields.
        if values.contains(.schemaVersion), try values.decode(Int.self, forKey: .schemaVersion) != Self.schemaVersion {
            throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: values, debugDescription: "Unsupported exclusion schema version")
        }
        for path in try values.decode([String].self, forKey: .paths) {
            try addPath(path)
        }
        for id in try values.decode([String].self, forKey: .categories) {
            guard let category = CandidateScan.Category.allCases.first(where: { $0.exclusionID == id }) else {
                throw DecodingError.dataCorruptedError(forKey: .categories, in: values, debugDescription: "Unknown candidate category")
            }
            categories.insert(category)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: StorageKey.self)
        try values.encode(Self.schemaVersion, forKey: .schemaVersion)
        try values.encode(paths, forKey: .paths)
        try values.encode(categories.map(\.exclusionID).sorted(), forKey: .categories)
    }

    private enum PathError: LocalizedError {
        case invalid

        var errorDescription: String? {
            "请输入以 / 开头的本地绝对路径，不能使用根目录 / 或包含 .. 路径段。"
        }
    }

    private static func normalizedPath(_ path: String) -> String? {
        normalizedComponents(path).map { "/" + $0.joined(separator: "/") }
    }

    private static func normalizedComponents(_ path: String) -> [String]? {
        guard path.unicodeScalars.first == "/", !path.utf8.contains(0) else { return nil }
        var components = splitPath(path).filter { $0 != "." }
        guard let first = components.first, !components.contains("..") else { return nil }
        // Match the system spellings of these two directories without resolving arbitrary links.
        if first == "tmp" || first == "var" { components.insert("private", at: 0) }
        return components
    }

    private static func splitPath(_ path: String) -> [String] {
        // POSIX uses "/" regardless of adjacent scalars; compare the resulting Strings normally.
        path.unicodeScalars.split(separator: "/").map(String.init)
    }
}

private extension CandidateScan.Category {
    var exclusionID: String {
        switch self {
        case .dependencies: "dependencies"
        case .build: "build"
        case .testCache: "testCache"
        }
    }
}
