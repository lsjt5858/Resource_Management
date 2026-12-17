import Darwin
import Foundation

/// F132: read-only audit of AI tool JSON configs for Hook and MCP entries that
/// reference a missing executable path. No command is executed, no PATH lookup
/// is attempted, and nothing is written, backed up, or removed.
public enum AIHookMCPAudit {
    public enum Kind: String, Sendable, Equatable {
        case hook = "Hook"
        case mcp = "MCP"
    }

    public struct Finding: Identifiable, Equatable, Sendable {
        public let id: String            // 相对配置路径|kind|entry|序号
        public let tool: String          // "Claude Code" 或 "Cursor"
        public let configPath: String    // 相对 root 的配置文件路径
        public let kind: Kind
        public let entry: String         // Hook 事件名或 MCP server 名称
        public let command: String       // 被引用且找不到的可执行路径，不含参数或环境变量

        public init(id: String, tool: String, configPath: String, kind: Kind, entry: String, command: String) {
            self.id = id
            self.tool = tool
            self.configPath = configPath
            self.kind = kind
            self.entry = entry
            self.command = command
        }
    }

    public struct Report: Equatable, Sendable {
        public let findings: [Finding]
        public let configsChecked: [String]
        public let unreadable: [String]
        public let skippedCommands: Int

        public init(findings: [Finding], configsChecked: [String], unreadable: [String], skippedCommands: Int) {
            self.findings = findings
            self.configsChecked = configsChecked
            self.unreadable = unreadable
            self.skippedCommands = skippedCommands
        }
    }

    private struct Config: Sendable {
        let tool: String
        let path: String
    }

    private static let configs: [Config] = [
        .init(tool: "Claude Code", path: ".claude/settings.json"),
        .init(tool: "Claude Code", path: ".claude/settings.local.json"),
        .init(tool: "Claude Code", path: ".claude.json"),
        .init(tool: "Cursor", path: ".cursor/mcp.json"),
        .init(tool: "Cursor", path: ".cursor/hooks.json")
    ]

    private static let maxConfigBytes = 1024 * 1024

    public static func audit(root: URL) -> Report {
        let empty = Report(findings: [], configsChecked: [], unreadable: [], skippedCommands: 0)
        guard root.isFileURL else { return empty }
        let rootFD = root.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        }
        guard rootFD >= 0 else { return empty }
        defer { close(rootFD) }

        var rawFindings: [RawFinding] = []
        var configsChecked: [String] = []
        var unreadable: [String] = []
        var skippedCommands = 0

        for config in configs {
            switch readConfig(rootFD: rootFD, relativePath: config.path) {
            case .absent:
                continue
            case .unreadable(let reason):
                unreadable.append("\(config.path): \(reason)")
            case .data(let data):
                guard let object = parseJSON(data) else {
                    unreadable.append("\(config.path): JSON 无法解析")
                    continue
                }
                configsChecked.append(config.path)
                var parser = Parser(tool: config.tool, configPath: config.path, root: root)
                parser.walk(object)
                rawFindings.append(contentsOf: parser.findings)
                skippedCommands += parser.skipped
            }
        }

        return Report(
            findings: makeFindings(rawFindings),
            configsChecked: configsChecked,
            unreadable: unreadable,
            skippedCommands: skippedCommands
        )
    }

    public static func local() -> Report {
        audit(root: FileManager.default.homeDirectoryForCurrentUser)
    }

    // MARK: - Bounded, no-follow config reading

    private enum ReadOutcome {
        case absent
        case unreadable(String)
        case data(Data)
    }

    private static func readConfig(rootFD: Int32, relativePath: String) -> ReadOutcome {
        let parts = relativePath.split(separator: "/").map(String.init)
        guard let fileName = parts.last,
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            return .unreadable("路径无效")
        }

        var currentFD = rootFD
        var ownsFD = false
        func closeOwned() {
            if ownsFD {
                close(currentFD)
                ownsFD = false
            }
        }

        // Walk every fixed component with O_NOFOLLOW so neither a symlinked
        // `.claude`/`.cursor` directory nor a symlinked config file is followed.
        for part in parts.dropLast() {
            let next = part.withCString {
                openat(currentFD, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            if next < 0 {
                let error = errno
                closeOwned()
                return readFailure(error)
            }
            closeOwned()
            currentFD = next
            ownsFD = true
        }

        let fd = fileName.withCString {
            openat(currentFD, $0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        let openError = errno
        closeOwned()
        guard fd >= 0 else { return readFailure(openError) }

        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }

        var info = stat()
        guard fstat(fd, &info) == 0 else { return .unreadable("无法读取文件信息") }
        guard (info.st_mode & S_IFMT) == S_IFREG else { return .unreadable("非常规文件") }
        guard info.st_size >= 0, info.st_size <= Int64(maxConfigBytes) else {
            return .unreadable("超过 1 MB 上限")
        }
        let data: Data
        do {
            data = try handle.read(upToCount: maxConfigBytes + 1) ?? Data()
        } catch {
            return .unreadable("读取失败")
        }
        guard data.count <= maxConfigBytes else { return .unreadable("超过 1 MB 上限") }
        return .data(data)
    }

    private static func readFailure(_ error: Int32) -> ReadOutcome {
        switch error {
        case ENOENT, ENOTDIR:
            return .absent
        case ELOOP:
            return .unreadable("符号链接")
        case EACCES, EPERM:
            return .unreadable("无读取权限")
        default:
            return .unreadable("无法读取")
        }
    }

    private static func parseJSON(_ data: Data) -> Any? {
        guard let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        if let dict = object as? [String: Any] { return dict }
        if let array = object as? [Any] { return array }
        return nil
    }

    // MARK: - Parsing

    private struct RawFinding: Equatable {
        let tool: String
        let configPath: String
        let kind: Kind
        let entry: String
        let command: String
    }

    private struct Parser {
        let tool: String
        let configPath: String
        let root: URL
        var findings: [RawFinding] = []
        var skipped = 0
        private var seen: Set<String> = []

        init(tool: String, configPath: String, root: URL) {
            self.tool = tool
            self.configPath = configPath
            self.root = root
        }

        mutating func walk(_ value: Any) {
            if let dict = value as? [String: Any] {
                if let servers = dict["mcpServers"] as? [String: Any] {
                    for (name, rawServer) in servers {
                        guard let server = rawServer as? [String: Any],
                              let rawCommand = server["command"] else { continue }
                        guard let command = rawCommand as? String else {
                            skipped += 1
                            continue
                        }
                        check(command: command, kind: .mcp, entry: name)
                    }
                }
                if let hooks = dict["hooks"] {
                    walkHooks(hooks, event: nil)
                }
                for (key, child) in dict where key != "hooks" && key != "mcpServers" {
                    if child is [String: Any] || child is [Any] {
                        walk(child)
                    }
                }
            } else if let array = value as? [Any] {
                for child in array where child is [String: Any] || child is [Any] {
                    walk(child)
                }
            }
        }

        mutating func walkHooks(_ value: Any, event: String?) {
            if let array = value as? [Any] {
                for child in array {
                    walkHooks(child, event: event)
                }
                return
            }
            guard let dict = value as? [String: Any] else { return }

            let hasCommand = dict.keys.contains("command")
            if hasCommand, let rawCommand = dict["command"] {
                if let command = rawCommand as? String {
                    check(command: command, kind: .hook, entry: hookEntry(event))
                } else {
                    skipped += 1
                }
            }
            if let nested = dict["hooks"] {
                walkHooks(nested, event: event)
            }
            if event == nil && !hasCommand && dict["hooks"] == nil {
                // Event map: keys are hook event names.
                for (name, child) in dict {
                    walkHooks(child, event: name)
                }
                return
            }
            for (key, child) in dict where key != "command" && key != "hooks" {
                if child is [String: Any] || child is [Any] {
                    walkHooks(child, event: event)
                }
            }
        }

        private func hookEntry(_ event: String?) -> String {
            guard let event, !event.isEmpty else { return "hooks" }
            return event
        }

        mutating func check(command: String, kind: Kind, entry: String) {
            guard let token = Self.firstToken(command) else {
                skipped += 1
                return
            }
            guard token.hasPrefix("/") || token.hasPrefix("~/") else {
                skipped += 1
                return
            }
            guard !token.utf8.contains(0) else {
                skipped += 1
                return
            }
            let path = expandedPath(token)
            var info = stat()
            let status = path.withCString { stat($0, &info) }
            if status == 0 { return }
            let error = errno
            guard error == ENOENT || error == ENOTDIR else {
                skipped += 1
                return
            }
            let key = "\(configPath)|\(kind.rawValue)|\(entry)|\(token)"
            guard seen.insert(key).inserted else { return }
            findings.append(
                RawFinding(tool: tool, configPath: configPath, kind: kind, entry: entry, command: token)
            )
        }

        private func expandedPath(_ token: String) -> String {
            guard token.hasPrefix("~/") else { return token }
            let relative = String(token.dropFirst(2))
            let base = root.path
            return base.hasSuffix("/") ? base + relative : base + "/" + relative
        }

        /// Extract the first shell-like token without evaluating the command.
        static func firstToken(_ raw: String) -> String? {
            let command = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let first = command.first else { return nil }
            if first == "\"" || first == "'" {
                let quote = first
                var token = ""
                var escaped = false
                var closed = false
                var index = command.index(after: command.startIndex)
                while index < command.endIndex {
                    let character = command[index]
                    if escaped {
                        token.append(character)
                        escaped = false
                    } else if character == "\\" && quote == "\"" {
                        escaped = true
                    } else if character == quote {
                        closed = true
                        break
                    } else {
                        token.append(character)
                    }
                    index = command.index(after: index)
                }
                guard closed else { return nil }
                return stripSurroundingQuotes(token)
            }
            let token = command.prefix { !$0.isWhitespace }
            return stripSurroundingQuotes(String(token))
        }

        private static func stripSurroundingQuotes(_ token: String) -> String {
            var result = token
            while result.count >= 2, let first = result.first, let last = result.last,
                  (first == "\"" || first == "'"), first == last {
                result.removeFirst()
                result.removeLast()
            }
            return result
        }
    }

    // MARK: - Stable ordering and identifiers

    private static func makeFindings(_ raw: [RawFinding]) -> [Finding] {
        let sorted = raw.sorted { lhs, rhs in
            if lhs.configPath != rhs.configPath { return lhs.configPath < rhs.configPath }
            if lhs.kind.rawValue != rhs.kind.rawValue { return lhs.kind.rawValue < rhs.kind.rawValue }
            if lhs.entry != rhs.entry { return lhs.entry < rhs.entry }
            return lhs.command < rhs.command
        }
        var ordinals: [String: Int] = [:]
        return sorted.map { item in
            let prefix = "\(item.configPath)|\(item.kind.rawValue)|\(item.entry)"
            let ordinal = (ordinals[prefix] ?? 0) + 1
            ordinals[prefix] = ordinal
            return Finding(
                id: "\(prefix)|\(ordinal)",
                tool: item.tool,
                configPath: item.configPath,
                kind: item.kind,
                entry: item.entry,
                command: item.command
            )
        }
    }
}
