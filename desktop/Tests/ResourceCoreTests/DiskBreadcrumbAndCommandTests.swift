import Foundation
import Testing
@testable import ResourceCore

// F035/F040 · 面包屑分段/上溯守卫 与 只读命令拼装 的纯模型契约。
// 不访问宿主目录之外的位置；存在性反例使用临时目录内的真实文件/目录。

@Suite struct DiskBreadcrumbModelTests {

    @Test func segmentsIncludeRootThroughCurrentInOrder() {
        let root = URL(fileURLWithPath: "/tmp/mole-bc-root")
        let current = root.appendingPathComponent("a/b")
        let segments = DiskBreadcrumb.segments(root: root, current: current)
        #expect(segments.map(\.label) == ["mole-bc-root", "a", "b"])
        #expect(segments.map(\.path) == [root.path, root.appendingPathComponent("a").path, current.path])
        #expect(segments.last?.isCurrent == true)
        #expect(segments.dropLast().allSatisfy { !$0.isCurrent })
    }

    @Test func segmentsWithoutRootStartAtLexicalRoot() {
        let current = URL(fileURLWithPath: "/Users/me/Downloads")
        let segments = DiskBreadcrumb.segments(root: nil, current: current)
        #expect(segments.first?.path == "/")
        #expect(segments.last?.path == current.path)
    }

    @Test func ancestorTargetAcceptsRootAndIntermediateDirectory() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("bc-\(UUID().uuidString)")
        let child = root.appendingPathComponent("a")
        let nested = child.appendingPathComponent("b")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        #expect(DiskBreadcrumb.ancestorTarget(current: nested, candidate: child, root: root)?.path == child.standardizedFileURL.path)
        #expect(DiskBreadcrumb.ancestorTarget(current: nested, candidate: root, root: root)?.path == root.standardizedFileURL.path)
        #expect(DiskBreadcrumb.ancestorTarget(current: child, candidate: root, root: root)?.path == root.standardizedFileURL.path)
    }

    @Test func ancestorTargetRejectsSiblingOutsideRootAndDescendant() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("bc-\(UUID().uuidString)")
        let child = root.appendingPathComponent("a")
        let nested = child.appendingPathComponent("b")
        let sibling = root.appendingPathComponent("other")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        try fm.createDirectory(at: sibling, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // 兄弟目录不是当前目录的祖先。
        #expect(DiskBreadcrumb.ancestorTarget(current: nested, candidate: sibling, root: root) == nil)
        // 根之外的绝对路径越界。
        #expect(DiskBreadcrumb.ancestorTarget(current: nested, candidate: URL(fileURLWithPath: "/etc"), root: root) == nil)
        // 后代路径不能上溯。
        #expect(DiskBreadcrumb.ancestorTarget(current: child, candidate: nested, root: root) == nil)
        // 含 `..` 分量的拼写拒绝。
        #expect(DiskBreadcrumb.ancestorTarget(current: nested, candidate: URL(fileURLWithPath: root.path + "/a/../other"), root: root) == nil)
    }

    @Test func ancestorTargetRejectsMissingPathAndFile() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("bc-\(UUID().uuidString)")
        let file = root.appendingPathComponent("note.txt")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: file)
        defer { try? fm.removeItem(at: root) }

        let missing = root.appendingPathComponent("gone")
        #expect(DiskBreadcrumb.ancestorTarget(current: root, candidate: missing, root: root) == nil)
        // 文件不能作为目录上溯目标。
        #expect(DiskBreadcrumb.ancestorTarget(current: root, candidate: file, root: root) == nil)
    }

    @Test func ancestorTargetRejectsTraversalSpellingBeforeNormalization() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("bc-\(UUID().uuidString)")
        let real = root.appendingPathComponent("real")
        let nested = real.appendingPathComponent("b")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // 原始拼写带 `..`：即使标准化后落到真实路径，也必须在标准化前拒绝。
        let traversal = URL(fileURLWithPath: root.path + "/real/../real")
        #expect(DiskBreadcrumb.ancestorTarget(current: nested, candidate: traversal, root: root) == nil)
    }

    @Test func ancestorTargetRejectsCrossRootSymlinkAncestorAndReplacedRoot() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("bc-\(UUID().uuidString)")
        let real = root.appendingPathComponent("real")
        let nested = real.appendingPathComponent("b")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // 目录祖先被换成指向根外的符号链接：解析后越界，拒绝。
        let escapeLink = root.appendingPathComponent("escape")
        try fm.createSymbolicLink(at: escapeLink, withDestinationURL: URL(fileURLWithPath: "/etc"))
        #expect(DiskBreadcrumb.ancestorTarget(current: nested, candidate: escapeLink, root: root) == nil)

        // 已选根现在是链接：不仅不能点击根，也不能借中间祖先跨出原根。
        let linkRoot = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("bc-middle-\(UUID().uuidString)")
        try fm.createSymbolicLink(at: linkRoot, withDestinationURL: root)
        defer { try? fm.removeItem(at: linkRoot) }
        let middle = linkRoot.appendingPathComponent("branch")
        try fm.createDirectory(at: root.appendingPathComponent("branch/leaf"), withIntermediateDirectories: true)
        #expect(DiskBreadcrumb.ancestorTarget(current: middle.appendingPathComponent("leaf"), candidate: middle, root: linkRoot) == nil)

        // 根自身被替换成符号链接（指向根外）：拒绝上溯到根。
        let replacedRoot = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("bc-root-\(UUID().uuidString)")
        try fm.createSymbolicLink(at: replacedRoot, withDestinationURL: URL(fileURLWithPath: "/etc"))
        defer { try? fm.removeItem(at: replacedRoot) }
        let inside = replacedRoot.appendingPathComponent("x")
        #expect(DiskBreadcrumb.ancestorTarget(current: inside, candidate: replacedRoot, root: replacedRoot) == nil)
    }
}

@Suite struct DiskReportVerifiedDirectoryTests {

    private func makeReport(root: URL, entries: [[String: Any]]) throws -> DiskReport {
        let data = try JSONSerialization.data(withJSONObject: [
            "path": root.path, "scan_status": "complete", "total_size": 1,
            "entries": entries
        ])
        return try JSONDecoder().decode(DiskReport.self, from: data)
    }

    @Test func verifiedDirectoryAcceptsListedExistingDirectory() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("vd-\(UUID().uuidString)")
        let docs = root.appendingPathComponent("docs")
        try fm.createDirectory(at: docs, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let report = try makeReport(root: root, entries: [[
            "name": "docs", "path": docs.path, "scan_status": "complete",
            "size": 1, "is_dir": true, "modified_at": "2026-12-15T00:00:00Z"
        ]])
        #expect(report.verifiedDirectoryURL(for: docs.path)?.path == docs.standardizedFileURL.path)

        let redirected = root.deletingLastPathComponent().appendingPathComponent("vd-link-\(UUID().uuidString)")
        try fm.createSymbolicLink(at: redirected, withDestinationURL: root)
        defer { try? fm.removeItem(at: redirected) }
        let pathThroughLink = redirected.appendingPathComponent("docs").path
        let oldReport = try makeReport(root: redirected, entries: [[
            "name": "docs", "path": pathThroughLink, "scan_status": "complete", "size": 1, "is_dir": true
        ]])
        #expect(oldReport.verifiedDirectoryURL(for: pathThroughLink) == nil)
    }

    @Test func verifiedDirectoryRejectsFileSymlinkOutsideAndSwappedTarget() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("vd-\(UUID().uuidString)")
        let docs = root.appendingPathComponent("docs")
        let note = root.appendingPathComponent("note.txt")
        let link = root.appendingPathComponent("escape")
        try fm.createDirectory(at: docs, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: note)
        try fm.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/etc"))
        defer { try? fm.removeItem(at: root) }

        let report = try makeReport(root: root, entries: [
            ["name": "docs", "path": docs.path, "scan_status": "complete", "size": 1, "is_dir": true],
            ["name": "note.txt", "path": note.path, "scan_status": "complete", "size": 1, "is_dir": false],
            ["name": "escape", "path": link.path, "scan_status": "complete", "size": 1, "is_dir": true]
        ])

        // 文件条目不是目录目标。
        #expect(report.verifiedDirectoryURL(for: note.path) == nil)
        // 符号链接目标拒绝跟随。
        #expect(report.verifiedDirectoryURL(for: link.path) == nil)
        // 未在本次报告列出的路径拒绝。
        #expect(report.verifiedDirectoryURL(for: root.appendingPathComponent("gone").path) == nil)

        // 条目原列目录，磁盘上已被换成文件：复核失败。
        let swapped = root.appendingPathComponent("swap")
        try Data("x".utf8).write(to: swapped)
        let swappedReport = try makeReport(root: root, entries: [[
            "name": "swap", "path": swapped.path, "scan_status": "complete",
            "size": 1, "is_dir": true
        ]])
        #expect(swappedReport.verifiedDirectoryURL(for: swapped.path) == nil)
    }
}

@Suite struct DiskReportEntryFlagTests {

    private func decodeReport(_ json: String) throws -> DiskReport {
        try JSONDecoder().decode(DiskReport.self, from: Data(json.utf8))
    }

    @Test func entryFlagsDefaultFalseAndDecodeTrue() throws {
        let report = try decodeReport("""
        {"path":"/x","scan_status":"complete","total_size":1,"entries":[
          {"name":"a","path":"/x/a","scan_status":"complete","size":1,"is_dir":true},
          {"name":"b","path":"/x/b","scan_status":"complete","size":1,"is_dir":true,"cleanable":true,"insight":true}
        ]}
        """)
        let entries = try #require(report.entries)
        #expect(entries[0].cleanable == false)
        #expect(entries[0].insight == false)
        #expect(entries[1].cleanable == true)
        #expect(entries[1].insight == true)
    }

    @Test func entryWrongTypeFlagsStayFalseAndRowKept() throws {
        let report = try decodeReport("""
        {"path":"/x","scan_status":"complete","total_size":1,"entries":[
          {"name":"c","path":"/x/c","scan_status":"complete","size":1,"is_dir":true,"cleanable":"yes","insight":1}
        ]}
        """)
        let entry = try #require(report.entries?.first)
        #expect(entry.cleanable == false)
        #expect(entry.insight == false)
    }
}

@Suite struct ReadRequestOverviewTests {
    @Test func overviewInvocationCarriesNoPathArgument() {
        let invocation = ReadRequest.overview.invocation
        #expect(invocation.file == "bin/analyze-go")
        // 无参概览：不拼目录参数，避免把概览口径当作某条目录的精确遍历。
        #expect(invocation.arguments == ["--json"])
        #expect(invocation.seconds == 90)
    }

    @Test func overviewChildEnvironmentDoesNotInjectRealHomeDiscovery() {
        // 概览子进程只拿基础只读环境；用户目录发现变量仅属于应用清单渠道，
        // 不得借此把真实 HOME 下的发现根带进概览读取。
        let env = ReadOnlyCLI.childEnvironment(for: .overview)
        #expect(env.allSatisfy { !$0.hasPrefix("MOLE_UNINSTALL_") })
    }
}

@Suite struct DiskReadOnlyCommandModelTests {    @Test func plainAbsolutePathBuildsQuotedAnalyzeCommand() {
        #expect(DiskReadOnlyCommand.analyzeCommand(for: "/Users/me/Projects/App") == "mo analyze '/Users/me/Projects/App'")
    }

    @Test func spaceAndSingleQuoteAreShellQuoted() {
        let command = DiskReadOnlyCommand.analyzeCommand(for: "/Users/me/My Project's Docs")
        #expect(command == "mo analyze '/Users/me/My Project'\\''s Docs'")
    }

    @Test func invalidSpellingProducesNoCommand() {
        #expect(DiskReadOnlyCommand.analyzeCommand(for: "relative/dir") == nil)
        #expect(DiskReadOnlyCommand.analyzeCommand(for: "/a/../b") == nil)
        #expect(DiskReadOnlyCommand.analyzeCommand(for: "/bad\0path") == nil)
    }
}
