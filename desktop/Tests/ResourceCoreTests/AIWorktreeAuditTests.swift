import Foundation
import Testing
@testable import ResourceCore

// MARK: - Stubs and fixtures

private enum StubFailure: Error, Sendable {
    case timeout
    case tooLarge
    case cancelled
    case failed
}

private enum StubOutcome: Sendable {
    case result(status: Int32, stdout: String, stderr: String)
    case data(status: Int32, stdout: Data, stderr: Data)
    case failure(StubFailure)
}

private struct StubGit: Sendable {
    var status: StubOutcome = .result(status: 0, stdout: "", stderr: "")
    var refs: StubOutcome = .result(status: 0, stdout: "refs/remotes/origin/main\n", stderr: "")
    var count: StubOutcome = .result(status: 0, stdout: "0\n", stderr: "")
    var log: StubOutcome = .result(status: 0, stdout: "1700000000\n", stderr: "")

    func outcome(for subcommand: String) -> StubOutcome {
        switch subcommand {
        case "status": status
        case "for-each-ref": refs
        case "rev-list": count
        case "log": log
        default: .failure(.failed)
        }
    }
}

private actor GitCallRecorder {
    struct Call: Sendable {
        let executable: String
        let arguments: [String]
        let timeout: TimeInterval
        let cap: UInt64
        let environment: [String]
    }

    private var calls: [Call] = []

    func append(_ call: Call) {
        calls.append(call)
    }

    func all() -> [Call] {
        calls
    }
}

private func gitSubcommand(_ arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: "-C"), index + 2 < arguments.count else {
        return nil
    }
    return arguments[index + 2]
}

private func makeRunner(
    recorder: GitCallRecorder? = nil,
    handler: @escaping @Sendable (_ subcommand: String, _ arguments: [String]) -> StubOutcome
) -> AIWorktreeAudit.CommandRunner {
    { executable, arguments, timeout, cap, environment in
        if let recorder {
            await recorder.append(.init(
                executable: executable.path,
                arguments: arguments,
                timeout: timeout,
                cap: cap,
                environment: environment
            ))
        }
        let command = gitSubcommand(arguments) ?? ""
        switch handler(command, arguments) {
        case .result(let status, let stdout, let stderr):
            return BoundedReadCommand.Result(
                status: status,
                stdout: Data(stdout.utf8),
                stderr: Data(stderr.utf8)
            )
        case .data(let status, let stdout, let stderr):
            return BoundedReadCommand.Result(status: status, stdout: stdout, stderr: stderr)
        case .failure(let failure):
            switch failure {
            case .timeout: throw CLIError.timeout
            case .tooLarge: throw CLIError.tooLarge
            case .cancelled: throw CancellationError()
            case .failed: throw CLIError.failed(1)
            }
        }
    }
}

private func makeRoot(_ label: String) throws -> URL {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("ai-worktree-\(label)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    return root
}

@discardableResult
private func writeFile(_ string: String, to url: URL) throws -> URL {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try Data(string.utf8).write(to: url)
    return url
}

private enum GitMarker {
    case directory
    case file(String)
    case symlink(URL)
    case none
}

@discardableResult
private func createWorktree(
    in root: URL,
    container: String = ".claude/worktrees",
    name: String,
    git: GitMarker = .directory
) throws -> URL {
    let fm = FileManager.default
    let dir = root
        .appendingPathComponent(container, isDirectory: true)
        .appendingPathComponent(name, isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let marker = dir.appendingPathComponent(".git")
    switch git {
    case .directory:
        try fm.createDirectory(at: marker, withIntermediateDirectories: false)
    case .file(let content):
        try writeFile(content, to: marker)
    case .symlink(let target):
        try fm.createSymbolicLink(at: marker, withDestinationURL: target)
    case .none:
        break
    }
    return dir
}

@discardableResult
private func makeLockedGitdir(
    in root: URL,
    name: String,
    locked: String?
) throws -> URL {
    let gitdir = root
        .appendingPathComponent("main/.git/worktrees/\(name)", isDirectory: true)
    try FileManager.default.createDirectory(at: gitdir, withIntermediateDirectories: true)
    if let locked {
        try writeFile(locked, to: gitdir.appendingPathComponent("locked"))
    }
    return gitdir
}

private func runScan(
    root: URL,
    containers: [String] = AIWorktreeAudit.defaultContainers,
    idleDays: Int = 30,
    now: Date,
    deadlineSeconds: Double = 8,
    git: URL? = URL(fileURLWithPath: "/injected/bin/git"),
    stub: StubGit = StubGit(),
    recorder: GitCallRecorder? = nil,
    handler: (@Sendable (_ subcommand: String, _ arguments: [String]) -> StubOutcome)? = nil
) async -> AIWorktreeAudit.Report {
    let runner = makeRunner(recorder: recorder) { command, arguments in
        if let handler { return handler(command, arguments) }
        return stub.outcome(for: command)
    }
    return await AIWorktreeAudit.scan(
        root: root,
        containers: containers,
        idleDays: idleDays,
        now: now,
        deadlineSeconds: deadlineSeconds,
        gitExecutable: git,
        runner: runner
    )
}

private func withSingleWorktree(
    label: String,
    status: StubOutcome,
    refs: StubOutcome = .result(status: 0, stdout: "refs/remotes/origin/main\n", stderr: ""),
    count: StubOutcome = .result(status: 0, stdout: "0\n", stderr: ""),
    log: StubOutcome = .result(status: 0, stdout: "1700000000\n", stderr: ""),
    git: URL? = URL(fileURLWithPath: "/injected/bin/git"),
    idleDays: Int = 30,
    now: Date = Date(timeIntervalSince1970: 1_800_000_000),
    deadlineSeconds: Double = 8,
    gitMarker: GitMarker = .directory,
    body: (AIWorktreeAudit.Report, AIWorktreeAudit.Worktree) async throws -> Void
) async throws {
    let fm = FileManager.default
    let root = try makeRoot(label)
    defer { try? fm.removeItem(at: root) }
    _ = try createWorktree(in: root, name: "feature", git: gitMarker)
    let report = await runScan(
        root: root,
        idleDays: idleDays,
        now: now,
        deadlineSeconds: deadlineSeconds,
        git: git,
        stub: StubGit(status: status, refs: refs, count: count, log: log)
    )
    let worktree = try #require(report.worktrees.first)
    try await body(report, worktree)
}

// MARK: - 1. Scope, order, links and missing git

@Test func worktreeScanUsesFixedContainerOrderAndSkipsLinkedAndNonDirectoryChildren() async throws {
    let fm = FileManager.default
    let root = try makeRoot("order")
    defer { try? fm.removeItem(at: root) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let timestamp = "\(Int(now.timeIntervalSince1970) - 60)\n"

    #expect(AIWorktreeAudit.defaultContainers == [
        ".claude/worktrees", ".codex/worktrees", ".t3/worktrees"
    ])

    // Containers are deliberately created in reverse order to prove the fixed container order.
    _ = try createWorktree(in: root, container: ".t3/worktrees", name: "zulu", git: .directory)
    _ = try createWorktree(in: root, container: ".codex/worktrees", name: "alpha", git: .directory)
    _ = try createWorktree(in: root, container: ".claude/worktrees", name: "beta", git: .directory)
    _ = try createWorktree(in: root, container: ".claude/worktrees", name: "alpha", git: .directory)
    _ = try createWorktree(in: root, container: ".codex/worktrees", name: "no-git", git: .none)

    // Symlinked child and regular file must be skipped without following.
    let outside = root.appendingPathComponent("outside-worktree", isDirectory: true)
    try fm.createDirectory(at: outside, withIntermediateDirectories: true)
    try fm.createDirectory(at: outside.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: false)
    try fm.createSymbolicLink(
        at: root.appendingPathComponent(".claude/worktrees/linked-child"),
        withDestinationURL: outside
    )
    try writeFile("not a directory", to: root.appendingPathComponent(".claude/worktrees/plain-file.txt"))

    let report = await runScan(
        root: root,
        now: now,
        stub: StubGit(log: .result(status: 0, stdout: timestamp, stderr: ""))
    )

    #expect(report.containersChecked == [".claude/worktrees", ".codex/worktrees", ".t3/worktrees"])
    #expect(report.worktrees.map(\.id) == [
        ".claude/worktrees/alpha",
        ".claude/worktrees/beta",
        ".codex/worktrees/alpha",
        ".codex/worktrees/no-git",
        ".t3/worktrees/zulu"
    ])
    #expect(report.worktrees.allSatisfy { !$0.path.hasPrefix("/") && !$0.id.hasPrefix("/") })
    #expect(!report.worktrees.contains { $0.path.contains("linked-child") })
    #expect(report.incomplete.contains {
        $0.contains(".claude/worktrees/linked-child") && $0.contains("符号链接")
    })
    #expect(report.incomplete.contains {
        $0.contains(".claude/worktrees/plain-file.txt") && $0.contains("不是真实目录")
    })
    #expect(fm.fileExists(atPath: outside.appendingPathComponent(".git").path))
    #expect(report.checkedAt == now)
    #expect(report.idleDays == 30)
    #expect(!String(describing: report).contains(root.path))

    let noGit = try #require(report.worktrees.first { $0.id == ".codex/worktrees/no-git" })
    #expect(noGit.state == .unknown("未发现 Git 元数据"))
    #expect(noGit.hasTrackedChanges == nil && noGit.hasLocalOnlyFiles == nil)
    #expect(noGit.uniqueCommitCount == nil && noGit.lastActivity == nil)
    #expect(!noGit.isIdleCandidate && !noGit.isCompletedCandidate)
    #expect(noGit.retentionNotes == ["存在无法核验项，保留不判候选"])
}

@Test func worktreeScanSkipsLinkedOrNonDirectoryContainersAndHandlesMissingGitOrRunnerFailure() async throws {
    let fm = FileManager.default
    let root = try makeRoot("containers")
    defer { try? fm.removeItem(at: root) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    let outsideContainer = root.appendingPathComponent("outside-container", isDirectory: true)
    _ = try createWorktree(in: root, container: "outside-container", name: "outside-tree", git: .directory)
    try fm.createDirectory(at: root.appendingPathComponent(".claude", isDirectory: true), withIntermediateDirectories: true)
    try fm.createSymbolicLink(
        at: root.appendingPathComponent(".claude/worktrees"),
        withDestinationURL: outsideContainer
    )
    try writeFile("not a directory", to: root.appendingPathComponent(".codex/worktrees"))
    // .t3/worktrees intentionally missing: silently skipped.

    let skipped = await runScan(root: root, now: now)
    #expect(skipped.worktrees.isEmpty)
    #expect(skipped.containersChecked.isEmpty)
    #expect(skipped.incomplete.contains {
        $0.contains(".claude/worktrees") && $0.contains("符号链接")
    })
    #expect(skipped.incomplete.contains {
        $0.contains(".codex/worktrees") && $0.contains("不是真实目录")
    })
    #expect(!skipped.incomplete.contains { $0.contains(".t3/worktrees") })
    #expect(fm.fileExists(atPath: outsideContainer.appendingPathComponent("outside-tree/.git").path))
    #expect(!String(describing: skipped).contains(root.path))

    // Valid .git but no usable git executable.
    let root2 = try makeRoot("no-git-binary")
    defer { try? fm.removeItem(at: root2) }
    _ = try createWorktree(in: root2, name: "feature", git: .directory)
    let noGitRecorder = GitCallRecorder()
    let noGitReport = await runScan(root: root2, now: now, git: nil, recorder: noGitRecorder)
    let noGit = try #require(noGitReport.worktrees.first)
    #expect(noGit.state == .unknown("未找到可用的 git"))
    #expect(!noGit.isLinkedWorktree && !noGit.isLocked && !noGit.hasSubmoduleConfig)
    #expect(noGit.hasTrackedChanges == nil && noGit.hasLocalOnlyFiles == nil)
    #expect(noGit.uniqueCommitCount == nil && noGit.lastActivity == nil)
    #expect(!noGit.isIdleCandidate && !noGit.isCompletedCandidate)
    #expect(await noGitRecorder.all().isEmpty)

    // Runner failures and diagnostics never turn into clean or leak stderr.
    let failing = await runScan(root: root2, now: now) { command, _ in
        switch command {
        case "status": return .result(status: 1, stdout: "", stderr: "SECRET-STDERR-TOKEN status")
        case "for-each-ref": return .result(status: 0, stdout: "refs/remotes/origin/main\n", stderr: "")
        case "rev-list": return .failure(.failed)
        case "log": return .result(status: 0, stdout: "", stderr: "SECRET-STDERR-TOKEN log")
        default: return .failure(.failed)
        }
    }
    let failedWorktree = try #require(failing.worktrees.first)
    if case .unknown(let reason) = failedWorktree.state {
        #expect(reason.contains("无法核验 Git 状态"))
        #expect(reason.contains("无法核验独有提交"))
        #expect(reason.contains("无法核验最近提交时间"))
    } else {
        Issue.record("expected unknown state, got \(failedWorktree.state)")
    }
    #expect(failedWorktree.hasTrackedChanges == nil && failedWorktree.hasLocalOnlyFiles == nil)
    #expect(!failedWorktree.isIdleCandidate && !failedWorktree.isCompletedCandidate)
    #expect(!String(describing: failing).contains("SECRET-STDERR-TOKEN"))
    #expect(!failing.incomplete.contains { $0.contains("SECRET-STDERR-TOKEN") })
}

// MARK: - 2. Status parsing

@Test func statusParsingCoversCleanDirtyUntrackedMixedRenameAndMalformedOutput() async throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let recent = "\(Int(now.timeIntervalSince1970) - 60)\n"
    let log = StubOutcome.result(status: 0, stdout: recent, stderr: "")

    let cases: [(name: String, status: StubOutcome, tracked: Bool, local: Bool)] = [
        ("clean", .result(status: 0, stdout: "", stderr: ""), false, false),
        ("tracked-modified", .result(status: 0, stdout: " M Sources/App.swift\0", stderr: ""), true, false),
        ("tracked-staged", .result(status: 0, stdout: "A  new-file.txt\0", stderr: ""), true, false),
        ("deleted", .result(status: 0, stdout: " D gone.txt\0", stderr: ""), true, false),
        ("untracked-only", .result(status: 0, stdout: "?? notes.txt\0", stderr: ""), false, true),
        ("mixed", .result(status: 0, stdout: "M  staged.swift\0?? folder/新 文件.txt\0", stderr: ""), true, true),
        ("rename-with-spaces", .result(status: 0, stdout: "R  new name.swift\0old name.swift\0?? local.txt\0", stderr: ""), true, true),
        ("worktree-rename", .result(status: 0, stdout: " R new.txt\0old.txt\0", stderr: ""), true, false),
        ("unmerged", .result(status: 0, stdout: "UU conflict.txt\0", stderr: ""), true, false)
    ]

    for testCase in cases {
        try await withSingleWorktree(
            label: "status-\(testCase.name)",
            status: testCase.status,
            log: log,
            now: now
        ) { _, worktree in
            #expect(worktree.hasTrackedChanges == testCase.tracked, "\(testCase.name)")
            #expect(worktree.hasLocalOnlyFiles == testCase.local, "\(testCase.name)")
            #expect(worktree.state == .ready, "\(testCase.name): \(worktree.state)")
            #expect(worktree.uniqueCommitCount == 0, "\(testCase.name)")
            #expect(worktree.lastActivity != nil, "\(testCase.name)")
        }
    }

    let malformed: [(String, StubOutcome)] = [
        ("garbage", .result(status: 0, stdout: "garbage", stderr: "")),
        ("empty-path", .result(status: 0, stdout: "?? \0", stderr: "")),
        ("missing-nul", .result(status: 0, stdout: "?? file.txt", stderr: "")),
        ("short", .result(status: 0, stdout: "?\0", stderr: "")),
        ("bad-code", .result(status: 0, stdout: "ZZ file.txt\0", stderr: "")),
        ("rename-missing-source", .result(status: 0, stdout: "R  new.txt\0", stderr: "")),
        ("nonzero-exit", .result(status: 1, stdout: "", stderr: "")),
        ("stderr-present", .result(status: 0, stdout: "", stderr: "warning")),
        ("too-large", .failure(.tooLarge)),
        ("timeout", .failure(.timeout)),
        ("runner-failed", .failure(.failed))
    ]

    for (name, status) in malformed {
        try await withSingleWorktree(
            label: "bad-status-\(name)",
            status: status,
            log: log,
            now: now
        ) { _, worktree in
            #expect(worktree.hasTrackedChanges == nil, "\(name)")
            #expect(worktree.hasLocalOnlyFiles == nil, "\(name)")
            #expect(worktree.state == .unknown("无法核验 Git 状态"), "\(name): \(worktree.state)")
            #expect(!worktree.isCompletedCandidate && !worktree.isIdleCandidate, "\(name)")
            // Independent checks still retain their verified facts.
            #expect(worktree.uniqueCommitCount == 0, "\(name)")
            #expect(worktree.lastActivity != nil, "\(name)")
        }
    }
}

// MARK: - 3. Unique commits

@Test func uniqueCommitsRequireRemoteRefsAndNeverTreatAllLocalHistoryAsUnique() async throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let recent = "\(Int(now.timeIntervalSince1970) - 60)\n"
    let old = "\(Int(now.timeIntervalSince1970) - 40 * 86_400)\n"
    let remote = StubOutcome.result(status: 0, stdout: "refs/remotes/origin/main\n", stderr: "")

    // No remote refs: unique count is unknown rather than counting all local commits,
    // and even old activity cannot make an unverified worktree an idle candidate.
    try await withSingleWorktree(
        label: "no-remote",
        status: .result(status: 0, stdout: "", stderr: ""),
        refs: .result(status: 0, stdout: "", stderr: ""),
        log: .result(status: 0, stdout: old, stderr: ""),
        now: now
    ) { _, worktree in
        #expect(worktree.uniqueCommitCount == nil)
        #expect(worktree.hasTrackedChanges == false && worktree.hasLocalOnlyFiles == false)
        #expect(worktree.lastActivity != nil)
        #expect(worktree.state == .unknown("未发现远端引用，无法判定独有提交"))
        #expect(!worktree.isCompletedCandidate && !worktree.isIdleCandidate)
    }

    // Remote refs and zero unique commits -> completed candidate.
    try await withSingleWorktree(
        label: "zero-unique",
        status: .result(status: 0, stdout: "", stderr: ""),
        refs: remote,
        count: .result(status: 0, stdout: "0\n", stderr: ""),
        log: .result(status: 0, stdout: recent, stderr: ""),
        now: now
    ) { _, worktree in
        #expect(worktree.state == .ready)
        #expect(worktree.uniqueCommitCount == 0)
        #expect(worktree.isCompletedCandidate)
        #expect(!worktree.isIdleCandidate)
        #expect(worktree.retentionNotes.contains("近期有提交活动"))
    }

    // Remote refs and >0 unique commits -> not completed, note carries the count.
    try await withSingleWorktree(
        label: "three-unique",
        status: .result(status: 0, stdout: "", stderr: ""),
        refs: remote,
        count: .result(status: 0, stdout: "3\n", stderr: ""),
        log: .result(status: 0, stdout: recent, stderr: ""),
        now: now
    ) { _, worktree in
        #expect(worktree.state == .ready)
        #expect(worktree.uniqueCommitCount == 3)
        #expect(!worktree.isCompletedCandidate)
        #expect(worktree.retentionNotes.contains("有 3 个独有提交"))
    }

    let countFailures: [(String, StubOutcome)] = [
        ("exit", .result(status: 1, stdout: "0\n", stderr: "")),
        ("stderr", .result(status: 0, stdout: "0\n", stderr: "warn")),
        ("text", .result(status: 0, stdout: "abc\n", stderr: "")),
        ("negative", .result(status: 0, stdout: "-1\n", stderr: "")),
        ("empty", .result(status: 0, stdout: "\n", stderr: "")),
        ("float", .result(status: 0, stdout: "1.5\n", stderr: "")),
        ("timeout", .failure(.timeout)),
        ("too-large", .failure(.tooLarge))
    ]
    for (name, outcome) in countFailures {
        try await withSingleWorktree(
            label: "bad-count-\(name)",
            status: .result(status: 0, stdout: "", stderr: ""),
            refs: remote,
            count: outcome,
            log: .result(status: 0, stdout: recent, stderr: ""),
            now: now
        ) { _, worktree in
            #expect(worktree.uniqueCommitCount == nil, "\(name)")
            #expect(worktree.state == .unknown("无法核验独有提交"), "\(name): \(worktree.state)")
            #expect(!worktree.isCompletedCandidate && !worktree.isIdleCandidate, "\(name)")
            #expect(worktree.hasTrackedChanges == false, "\(name)")
            #expect(worktree.lastActivity != nil, "\(name)")
        }
    }

    // Failure while probing remote refs.
    try await withSingleWorktree(
        label: "refs-failed",
        status: .result(status: 0, stdout: "", stderr: ""),
        refs: .failure(.failed),
        log: .result(status: 0, stdout: recent, stderr: ""),
        now: now
    ) { _, worktree in
        #expect(worktree.uniqueCommitCount == nil)
        #expect(worktree.state == .unknown("无法核验远端引用"))
        #expect(worktree.hasTrackedChanges == false && worktree.lastActivity != nil)
        #expect(!worktree.isCompletedCandidate)
    }
}

// MARK: - 4. Lock detection

@Test func lockDetectionUsesGitdirLockedRegularFileAndStaysConservativeOnBadPaths() async throws {
    let fm = FileManager.default
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let recent = "\(Int(now.timeIntervalSince1970) - 60)\n"
    let stub = StubGit(log: .result(status: 0, stdout: recent, stderr: ""))

    // Absolute gitdir inside the scan root with a regular locked file.
    do {
        let root = try makeRoot("locked-absolute")
        defer { try? fm.removeItem(at: root) }
        let gitdir = try makeLockedGitdir(in: root, name: "feature", locked: "locked-by-user\n")
        _ = try createWorktree(in: root, name: "feature", git: .file("gitdir: \(gitdir.path)\n"))
        let report = await runScan(root: root, now: now, stub: stub)
        let worktree = try #require(report.worktrees.first)
        #expect(worktree.isLinkedWorktree)
        #expect(worktree.isLocked)
        #expect(worktree.state == .ready)
        #expect(!worktree.isCompletedCandidate)
        #expect(worktree.retentionNotes.contains("工作树已锁定"))
        #expect(try Data(contentsOf: gitdir.appendingPathComponent("locked"))
            == Data("locked-by-user\n".utf8))
        #expect(!String(describing: report).contains(root.path))
        #expect(!String(describing: report).contains(gitdir.path))
    }

    // Relative gitdir lexically resolved inside the scan root.
    do {
        let root = try makeRoot("locked-relative")
        defer { try? fm.removeItem(at: root) }
        _ = try makeLockedGitdir(in: root, name: "rel-tree", locked: "reason\n")
        _ = try createWorktree(
            in: root,
            name: "rel-tree",
            git: .file("gitdir: ../../../main/.git/worktrees/rel-tree\n")
        )
        let report = await runScan(root: root, now: now, stub: stub)
        let worktree = try #require(report.worktrees.first)
        #expect(worktree.isLinkedWorktree)
        #expect(worktree.isLocked)
        #expect(worktree.state == .ready)
        #expect(!worktree.isCompletedCandidate)
    }

    // Missing locked file is a resolved false, not unknown; .git directory also false.
    do {
        let root = try makeRoot("unlocked")
        defer { try? fm.removeItem(at: root) }
        let gitdir = try makeLockedGitdir(in: root, name: "unlocked", locked: nil)
        _ = try createWorktree(in: root, name: "unlocked", git: .file("gitdir: \(gitdir.path)\n"))
        _ = try createWorktree(in: root, name: "standalone", git: .directory)
        let report = await runScan(root: root, now: now, stub: stub)
        #expect(report.worktrees.map(\.id) == [
            ".claude/worktrees/standalone", ".claude/worktrees/unlocked"
        ])
        let linked = try #require(report.worktrees.first { $0.name == "unlocked" })
        #expect(linked.isLinkedWorktree && !linked.isLocked)
        #expect(linked.state == .ready && linked.isCompletedCandidate)
        let standalone = try #require(report.worktrees.first { $0.name == "standalone" })
        #expect(!standalone.isLinkedWorktree && !standalone.isLocked)
        #expect(standalone.state == .ready && standalone.isCompletedCandidate)
    }

    // locked being a symlink is not followed, not read, and not treated as locked.
    do {
        let root = try makeRoot("locked-symlink")
        let outside = try makeRoot("locked-outside")
        defer {
            try? fm.removeItem(at: root)
            try? fm.removeItem(at: outside)
        }
        let secret = try writeFile("SECRET-LOCK-TARGET\n", to: outside.appendingPathComponent("secret"))
        let gitdir = try makeLockedGitdir(in: root, name: "feature", locked: nil)
        try fm.createSymbolicLink(
            at: gitdir.appendingPathComponent("locked"),
            withDestinationURL: secret
        )
        _ = try createWorktree(in: root, name: "feature", git: .file("gitdir: \(gitdir.path)\n"))
        let report = await runScan(root: root, now: now, stub: stub)
        let worktree = try #require(report.worktrees.first)
        #expect(!worktree.isLocked)
        #expect(worktree.state == .unknown("锁定标记不是普通文件"))
        #expect(!worktree.isCompletedCandidate && !worktree.isIdleCandidate)
        #expect(try Data(contentsOf: secret) == Data("SECRET-LOCK-TARGET\n".utf8))
        #expect(!String(describing: report).contains("SECRET-LOCK-TARGET"))
        #expect(!String(describing: report).contains(outside.path))
    }

    // Malformed .git file, oversized .git file, missing gitdir, and gitdir outside root.
    let badMarkers: [(String, GitMarker, String)] = [
        ("bad-format", .file("not a gitdir file\n"), "无法解析工作树 gitdir"),
        ("oversized", .file(String(repeating: "a", count: 70_000)), "无法解析工作树 gitdir"),
        ("missing-gitdir", .file("gitdir: ../../../main/.git/worktrees/missing\n"), "无法核验锁定状态"),
        ("relative-escape", .file("gitdir: ../../../../outside-gitdir/worktrees/escape\n"), "gitdir 超出扫描范围")
    ]
    for (name, marker, expectedReason) in badMarkers {
        do {
            let root = try makeRoot(name)
            defer { try? fm.removeItem(at: root) }
            _ = try createWorktree(in: root, name: "feature", git: marker)
            let report = await runScan(root: root, now: now, stub: stub)
            let worktree = try #require(report.worktrees.first)
            #expect(worktree.isLinkedWorktree, "\(name)")
            #expect(!worktree.isLocked, "\(name)")
            #expect(worktree.state == .unknown(expectedReason), "\(name): \(worktree.state)")
            #expect(!worktree.isCompletedCandidate, "\(name)")
            // Git checks still ran and retained independent facts.
            #expect(worktree.hasTrackedChanges == false, "\(name)")
            #expect(worktree.uniqueCommitCount == 0, "\(name)")
        }
    }

    // Absolute gitdir pointing outside the scan root must not be read.
    do {
        let root = try makeRoot("outside-gitdir-root")
        let outside = try makeRoot("outside-gitdir-main")
        defer {
            try? fm.removeItem(at: root)
            try? fm.removeItem(at: outside)
        }
        let outsideGitdir = outside.appendingPathComponent("main/.git/worktrees/escape", isDirectory: true)
        try fm.createDirectory(at: outsideGitdir, withIntermediateDirectories: true)
        try writeFile("outside-lock", to: outsideGitdir.appendingPathComponent("locked"))
        _ = try createWorktree(in: root, name: "feature", git: .file("gitdir: \(outsideGitdir.path)\n"))
        let report = await runScan(root: root, now: now, stub: stub)
        let worktree = try #require(report.worktrees.first)
        #expect(worktree.state == .unknown("gitdir 超出扫描范围"))
        #expect(!worktree.isLocked && !worktree.isCompletedCandidate)
        #expect(!String(describing: report).contains(outside.path))
        #expect(!String(describing: report).contains(root.path))
        #expect(try Data(contentsOf: outsideGitdir.appendingPathComponent("locked"))
            == Data("outside-lock".utf8))
    }

    // Symlinked .git metadata is never followed or read.
    do {
        let root = try makeRoot("git-symlink")
        defer { try? fm.removeItem(at: root) }
        let target = root.appendingPathComponent("main/.git", isDirectory: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        try writeFile("target-lock", to: target.appendingPathComponent("locked"))
        _ = try createWorktree(in: root, name: "feature", git: .symlink(target))
        let recorder = GitCallRecorder()
        let report = await runScan(root: root, now: now, stub: stub, recorder: recorder)
        let worktree = try #require(report.worktrees.first)
        #expect(!worktree.isLinkedWorktree)
        #expect(!worktree.isLocked)
        #expect(worktree.state == .unknown(".git 为符号链接，未跟随"))
        #expect(!worktree.isCompletedCandidate && !worktree.isIdleCandidate)
        #expect(await recorder.all().isEmpty)
        #expect(!String(describing: report).contains(target.path))
    }
}

// MARK: - 5. Submodule configuration

@Test func submoduleConfigIsRegularFileOnlyAndNeverFollowsSymlinks() async throws {
    let fm = FileManager.default
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let old = "\(Int(now.timeIntervalSince1970) - 40 * 86_400)\n"
    let stub = StubGit(log: .result(status: 0, stdout: old, stderr: ""))

    // Regular .gitmodules -> true, not completed, note present, content untouched.
    do {
        let root = try makeRoot("submodule-regular")
        defer { try? fm.removeItem(at: root) }
        let dir = try createWorktree(in: root, name: "feature", git: .directory)
        let modules = try writeFile(
            "[submodule \"x\"]\n\tpath = libs/x\n\turl = https://example.invalid/x.git\n",
            to: dir.appendingPathComponent(".gitmodules")
        )
        let original = try Data(contentsOf: modules)
        let report = await runScan(root: root, now: now, stub: stub)
        let worktree = try #require(report.worktrees.first)
        #expect(worktree.state == .ready)
        #expect(worktree.hasSubmoduleConfig)
        #expect(!worktree.isCompletedCandidate)
        #expect(worktree.retentionNotes == ["发现子模块配置，未展开校验"])
        #expect(try Data(contentsOf: modules) == original)
    }

    // Absent .gitmodules -> false and still eligible for completed candidate.
    do {
        let root = try makeRoot("submodule-absent")
        defer { try? fm.removeItem(at: root) }
        _ = try createWorktree(in: root, name: "feature", git: .directory)
        let report = await runScan(root: root, now: now, stub: stub)
        let worktree = try #require(report.worktrees.first)
        #expect(worktree.state == .ready)
        #expect(!worktree.hasSubmoduleConfig)
        #expect(worktree.isCompletedCandidate)
    }

    // Symlinked .gitmodules -> false + unknown, target never read.
    do {
        let root = try makeRoot("submodule-symlink")
        let outside = try makeRoot("submodule-outside")
        defer {
            try? fm.removeItem(at: root)
            try? fm.removeItem(at: outside)
        }
        let secret = try writeFile(
            "SECRET-MODULES-CONTENT\n",
            to: outside.appendingPathComponent("gitmodules-secret")
        )
        let dir = try createWorktree(in: root, name: "feature", git: .directory)
        try fm.createSymbolicLink(
            at: dir.appendingPathComponent(".gitmodules"),
            withDestinationURL: secret
        )
        let report = await runScan(root: root, now: now, stub: stub)
        let worktree = try #require(report.worktrees.first)
        #expect(!worktree.hasSubmoduleConfig)
        #expect(worktree.state == .unknown("子模块配置为符号链接，未跟随"))
        #expect(!worktree.isCompletedCandidate && !worktree.isIdleCandidate)
        #expect(worktree.hasTrackedChanges == false && worktree.uniqueCommitCount == 0)
        #expect(try Data(contentsOf: secret) == Data("SECRET-MODULES-CONTENT\n".utf8))
        #expect(!String(describing: report).contains("SECRET-MODULES-CONTENT"))
        #expect(!String(describing: report).contains(outside.path))
    }

    // Non-regular .gitmodules (directory) -> false + unknown.
    do {
        let root = try makeRoot("submodule-directory")
        defer { try? fm.removeItem(at: root) }
        let dir = try createWorktree(in: root, name: "feature", git: .directory)
        try fm.createDirectory(
            at: dir.appendingPathComponent(".gitmodules"),
            withIntermediateDirectories: false
        )
        let report = await runScan(root: root, now: now, stub: stub)
        let worktree = try #require(report.worktrees.first)
        #expect(!worktree.hasSubmoduleConfig)
        #expect(worktree.state == .unknown("子模块配置不是普通文件"))
        #expect(!worktree.isCompletedCandidate)
    }
}

// MARK: - 6. Activity boundaries and candidate matrix

@Test func idleThresholdUsesStrictBoundaryAndCompletedRequiresAllConditions() async throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let day: TimeInterval = 86_400
    let threshold = 30 * day
    func stamp(_ date: Date) -> StubOutcome {
        .result(status: 0, stdout: "\(Int(date.timeIntervalSince1970))\n", stderr: "")
    }
    let cleanStatus = StubOutcome.result(status: 0, stdout: "", stderr: "")

    // Exactly at threshold is NOT idle (strict >); completed is still true.
    let exact = now.addingTimeInterval(-threshold)
    try await withSingleWorktree(label: "exact-boundary", status: cleanStatus, log: stamp(exact), now: now) { report, worktree in
        #expect(report.idleDays == 30)
        #expect(worktree.lastActivity == exact)
        #expect(worktree.state == .ready)
        #expect(!worktree.isIdleCandidate)
        #expect(worktree.isCompletedCandidate)
    }

    // threshold - 1s -> not idle
    try await withSingleWorktree(
        label: "under-boundary",
        status: cleanStatus,
        log: stamp(now.addingTimeInterval(-(threshold - 1))),
        now: now
    ) { _, worktree in
        #expect(!worktree.isIdleCandidate)
        #expect(worktree.isCompletedCandidate)
    }

    // threshold + 1s -> idle
    try await withSingleWorktree(
        label: "over-boundary",
        status: cleanStatus,
        log: stamp(now.addingTimeInterval(-(threshold + 1))),
        now: now
    ) { _, worktree in
        #expect(worktree.isIdleCandidate)
        #expect(worktree.isCompletedCandidate)
    }

    // Dirty + local-only old worktree is an idle candidate but must show retention reasons.
    try await withSingleWorktree(
        label: "dirty-idle",
        status: .result(status: 0, stdout: " M tracked.swift\0?? local.txt\0", stderr: ""),
        log: stamp(now.addingTimeInterval(-(threshold + 1))),
        now: now
    ) { _, worktree in
        #expect(worktree.state == .ready)
        #expect(worktree.isIdleCandidate)
        #expect(!worktree.isCompletedCandidate)
        #expect(worktree.retentionNotes == [
            "有已跟踪文件的未提交改动", "有仅本地文件（未跟踪）"
        ])
    }

    // Unique commits old worktree is idle but not completed.
    try await withSingleWorktree(
        label: "unique-idle",
        status: cleanStatus,
        count: .result(status: 0, stdout: "2\n", stderr: ""),
        log: stamp(now.addingTimeInterval(-(threshold + 1))),
        now: now
    ) { _, worktree in
        #expect(worktree.isIdleCandidate)
        #expect(!worktree.isCompletedCandidate)
        #expect(worktree.retentionNotes == ["有 2 个独有提交"])
    }

    // idleDays <= 0 is normalized to 0 days; only strictly past activity counts.
    try await withSingleWorktree(
        label: "zero-days-past",
        status: cleanStatus,
        log: stamp(now.addingTimeInterval(-1)),
        idleDays: 0,
        now: now
    ) { report, worktree in
        #expect(report.idleDays == 0)
        #expect(worktree.isIdleCandidate)
        #expect(worktree.isCompletedCandidate)
    }
    try await withSingleWorktree(
        label: "zero-days-now",
        status: cleanStatus,
        log: stamp(now),
        idleDays: 0,
        now: now
    ) { report, worktree in
        #expect(report.idleDays == 0)
        #expect(worktree.lastActivity == now)
        #expect(!worktree.isIdleCandidate)
        #expect(worktree.isCompletedCandidate)
    }
    try await withSingleWorktree(
        label: "negative-days-past",
        status: cleanStatus,
        log: stamp(now.addingTimeInterval(-1)),
        idleDays: -5,
        now: now
    ) { report, worktree in
        #expect(report.idleDays == 0)
        #expect(worktree.isIdleCandidate)
    }
    try await withSingleWorktree(
        label: "negative-days-now",
        status: cleanStatus,
        log: stamp(now),
        idleDays: -5,
        now: now
    ) { report, worktree in
        #expect(report.idleDays == 0)
        #expect(!worktree.isIdleCandidate)
    }

    // Future activity is not idle and is described as recent activity.
    let future = now.addingTimeInterval(3600)
    try await withSingleWorktree(label: "future-activity", status: cleanStatus, log: stamp(future), now: now) { _, worktree in
        #expect(worktree.lastActivity == future)
        #expect(worktree.state == .ready)
        #expect(!worktree.isIdleCandidate)
        #expect(worktree.isCompletedCandidate)
        #expect(worktree.retentionNotes.contains("近期有提交活动"))
    }

    // Completed candidate requires every condition; single deviations fail.
    let deviations: [(String, StubOutcome, StubOutcome)] = [
        ("tracked", .result(status: 0, stdout: "M  tracked.swift\0", stderr: ""), .result(status: 0, stdout: "0\n", stderr: "")),
        ("local", .result(status: 0, stdout: "?? local.txt\0", stderr: ""), .result(status: 0, stdout: "0\n", stderr: "")),
        ("unique", cleanStatus, .result(status: 0, stdout: "1\n", stderr: ""))
    ]
    for (name, status, count) in deviations {
        try await withSingleWorktree(
            label: "completed-deviation-\(name)",
            status: status,
            count: count,
            log: stamp(now.addingTimeInterval(-60)),
            now: now
        ) { _, worktree in
            #expect(worktree.state == .ready, "\(name)")
            #expect(!worktree.isCompletedCandidate, "\(name)")
        }
    }

    // Missing or invalid activity time is unknown and never a candidate.
    let badActivity: [(String, StubOutcome)] = [
        ("empty", .result(status: 0, stdout: "", stderr: "")),
        ("blank", .result(status: 0, stdout: "\n", stderr: "")),
        ("text", .result(status: 0, stdout: "abc\n", stderr: "")),
        ("negative", .result(status: 0, stdout: "-5\n", stderr: "")),
        ("two-values", .result(status: 0, stdout: "12 34\n", stderr: "")),
        ("exit", .result(status: 1, stdout: "1700000000\n", stderr: "")),
        ("stderr", .result(status: 0, stdout: "1700000000\n", stderr: "warn")),
        ("timeout", .failure(.timeout)),
        ("too-large", .failure(.tooLarge))
    ]
    for (name, outcome) in badActivity {
        try await withSingleWorktree(
            label: "bad-activity-\(name)",
            status: cleanStatus,
            log: outcome,
            now: now
        ) { _, worktree in
            #expect(worktree.lastActivity == nil, "\(name)")
            #expect(worktree.state == .unknown("无法核验最近提交时间"), "\(name): \(worktree.state)")
            #expect(!worktree.isIdleCandidate && !worktree.isCompletedCandidate, "\(name)")
            // Independently verified fields are retained.
            #expect(worktree.hasTrackedChanges == false, "\(name)")
            #expect(worktree.hasLocalOnlyFiles == false, "\(name)")
            #expect(worktree.uniqueCommitCount == 0, "\(name)")
        }
    }
}

// MARK: - 7. Report hygiene, read-only behavior, determinism, interruption

@Test func reportIsDeterministicReadOnlyAndNeverLeaksHostPathsOrDiagnostics() async throws {
    let fm = FileManager.default
    let root = try makeRoot("hygiene")
    defer { try? fm.removeItem(at: root) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let old = "\(Int(now.timeIntervalSince1970) - 40 * 86_400)\n"

    let alpha = try createWorktree(in: root, name: "alpha", git: .directory)
    let modules = try writeFile("[submodule \"libs/a\"]\n", to: alpha.appendingPathComponent(".gitmodules"))
    let beta = try createWorktree(
        in: root,
        name: "beta",
        git: .file("gitdir: ../../../main/.git/worktrees/beta\n")
    )
    let betaGitdir = try makeLockedGitdir(in: root, name: "beta", locked: "locked-secret\n")
    let localFile = try writeFile("keep local content\n", to: beta.appendingPathComponent("local.txt"))
    let trackedFile = try writeFile("tracked content\n", to: beta.appendingPathComponent("tracked.swift"))
    try fm.createSymbolicLink(
        at: root.appendingPathComponent(".claude/worktrees/link-child"),
        withDestinationURL: alpha
    )

    let trackedPaths = [
        modules,
        localFile,
        trackedFile,
        betaGitdir.appendingPathComponent("locked"),
        beta.appendingPathComponent(".git")
    ]
    let originalData = try trackedPaths.map { try Data(contentsOf: $0) }
    let originalDates = try trackedPaths.map {
        try fm.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date
    }

    let gitURL = URL(fileURLWithPath: "/injected/private/bin/git")
    let recorder = GitCallRecorder()
    let handler: @Sendable (String, [String]) -> StubOutcome = { command, arguments in
        guard let index = arguments.firstIndex(of: "-C"), index + 1 < arguments.count else {
            return .failure(.failed)
        }
        let path = arguments[index + 1]
        let isBeta = path.hasSuffix("/beta")
        switch command {
        case "status":
            return isBeta
                ? .result(status: 0, stdout: " M tracked.swift\0?? local.txt\0", stderr: "")
                : .result(status: 0, stdout: "", stderr: "")
        case "for-each-ref":
            return .result(status: 0, stdout: "refs/remotes/origin/main\n", stderr: "")
        case "rev-list":
            return .result(status: 0, stdout: isBeta ? "2\n" : "0\n", stderr: "")
        case "log":
            return .result(status: 0, stdout: old, stderr: "")
        default:
            return .failure(.failed)
        }
    }

    let first = await runScan(
        root: root,
        now: now,
        git: gitURL,
        recorder: recorder,
        handler: handler
    )
    let second = await runScan(
        root: root,
        now: now,
        git: gitURL,
        handler: handler
    )

    #expect(first == second)
    #expect(first.checkedAt == now)
    #expect(first.containersChecked == [".claude/worktrees"])
    #expect(first.worktrees.map(\.id) == [
        ".claude/worktrees/alpha", ".claude/worktrees/beta"
    ])
    #expect(first.incomplete == [".claude/worktrees/link-child：符号链接，未跟随"])

    let alphaTree = try #require(first.worktrees.first { $0.name == "alpha" })
    let betaTree = try #require(first.worktrees.first { $0.name == "beta" })
    #expect(alphaTree.state == .ready && alphaTree.hasSubmoduleConfig && !alphaTree.isCompletedCandidate)
    #expect(alphaTree.retentionNotes == ["发现子模块配置，未展开校验"])
    #expect(betaTree.state == .ready && betaTree.isLinkedWorktree && betaTree.isLocked)
    #expect(betaTree.retentionNotes == [
        "有已跟踪文件的未提交改动",
        "有仅本地文件（未跟踪）",
        "有 2 个独有提交",
        "工作树已锁定"
    ])
    #expect(alphaTree.isIdleCandidate && betaTree.isIdleCandidate)

    // No host paths, injected executable paths, stderr or locked content leak.
    let described = String(describing: first)
    for marker in [root.path, gitURL.path, "/injected/private", "locked-secret",
                   "keep local content", "tracked content"] {
        #expect(!described.contains(marker))
    }
    #expect(!first.incomplete.contains { $0.contains(root.path) || $0.hasPrefix("/") })

    // Verify only read-only Git commands with bounded time/output and safe environment.
    let calls = await recorder.all()
    #expect(calls.count == 8)
    let allowed = ["status", "for-each-ref", "rev-list", "log"]
    for call in calls {
        #expect(call.executable == gitURL.path)
        #expect(Array(call.arguments.prefix(2)) == ["--no-pager", "-c"])
        #expect(call.arguments.contains("core.fsmonitor=false"))
        #expect(call.arguments.contains("-C"))
        let command = try #require(gitSubcommand(call.arguments))
        #expect(allowed.contains(command))
        #expect(call.timeout > 0 && call.timeout <= 1.5)
        #expect(call.cap > 0 && call.cap <= 2 * 1024 * 1024)
        for entry in [
            "GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=/dev/null", "GIT_OPTIONAL_LOCKS=0",
            "GIT_TERMINAL_PROMPT=0", "GIT_NO_LAZY_FETCH=1"
        ] {
            #expect(call.environment.contains(entry))
        }
        for forbidden in ["fetch", "gc", "checkout", "reset", "clean", "commit",
                          "pull", "push", "merge", "rebase", "worktree", "prune", "rm", "add"] {
            #expect(!call.arguments.contains(forbidden))
        }
    }

    // Fixture content and modification times are unchanged (read-only).
    #expect(try trackedPaths.map { try Data(contentsOf: $0) } == originalData)
    let afterDates = try trackedPaths.map {
        try fm.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date
    }
    #expect(afterDates == originalDates)
}

@Test func cancellationTimeoutAndDeadlineAreReportedConservativelyWithoutCrashing() async throws {
    let fm = FileManager.default
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let recent = "\(Int(now.timeIntervalSince1970) - 60)\n"

    // Runner cancellation maps to a consistent unknown reason and stops candidates.
    let root = try makeRoot("cancel")
    defer { try? fm.removeItem(at: root) }
    _ = try createWorktree(in: root, name: "feature", git: .directory)
    let cancelled = await runScan(root: root, now: now) { command, _ in
        if command == "status" { return .failure(.cancelled) }
        return .result(status: 0, stdout: "", stderr: "")
    }
    let cancelledTree = try #require(cancelled.worktrees.first)
    #expect(cancelledTree.state == .unknown("检查已取消"))
    #expect(!cancelledTree.isIdleCandidate && !cancelledTree.isCompletedCandidate)
    #expect(cancelledTree.retentionNotes == ["存在无法核验项，保留不判候选"])
    #expect(cancelled.incomplete.contains { $0.contains("已取消") })

    // Pre-cancelled task stops before scanning and reports the cancellation.
    let preCancelled = await Task { () -> AIWorktreeAudit.Report in
        withUnsafeCurrentTask { task in
            if let task { task.cancel() }
        }
        return await runScan(root: root, now: now)
    }.value
    #expect(preCancelled.worktrees.isEmpty)
    #expect(preCancelled.containersChecked.isEmpty)
    #expect(preCancelled.incomplete.contains { $0.contains("已取消") })

    // Zero deadline budget reports timeout without touching the runner.
    let recorder = GitCallRecorder()
    let expired = await runScan(
        root: root,
        now: now,
        deadlineSeconds: 0,
        stub: StubGit(log: .result(status: 0, stdout: recent, stderr: "")),
        recorder: recorder
    )
    #expect(expired.worktrees.isEmpty)
    #expect(expired.incomplete.contains { $0.contains("超时") })
    #expect(await recorder.all().isEmpty)
}

@Test func activityTimeoutsAndOutputLimitsKeepOtherIndependentReadings() async throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let recent = "\(Int(now.timeIntervalSince1970) - 60)\n"

    // Status timeout / output limit already covered in status tests; verify explicit
    // per-command timeout never turns into ready, and log timeout retains status fields.
    try await withSingleWorktree(
        label: "log-timeout",
        status: .result(status: 0, stdout: "?? local.txt\0", stderr: ""),
        log: .failure(.timeout),
        now: now
    ) { _, worktree in
        #expect(worktree.lastActivity == nil)
        #expect(worktree.state == .unknown("无法核验最近提交时间"))
        #expect(worktree.hasLocalOnlyFiles == true)
        #expect(worktree.hasTrackedChanges == false)
        #expect(!worktree.isIdleCandidate && !worktree.isCompletedCandidate)
    }

    try await withSingleWorktree(
        label: "refs-too-large",
        status: .result(status: 0, stdout: "", stderr: ""),
        refs: .failure(.tooLarge),
        log: .result(status: 0, stdout: recent, stderr: ""),
        now: now
    ) { _, worktree in
        #expect(worktree.uniqueCommitCount == nil)
        #expect(worktree.state == .unknown("无法核验远端引用"))
        #expect(worktree.lastActivity != nil)
        #expect(!worktree.isCompletedCandidate)
    }
}
