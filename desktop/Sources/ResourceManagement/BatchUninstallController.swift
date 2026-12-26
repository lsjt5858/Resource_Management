import AppKit
import Combine
import Foundation
import ResourceCore

enum BatchUninstallOutcome: Equatable, Sendable {
    case removedAppAndData
    case removedAppWithDataFailures([String])
    case clearedData
    case blocked(String)
    case failed(String)

    var title: String {
        switch self {
        case .removedAppAndData: return "已卸载应用并清理所选数据"
        case .removedAppWithDataFailures:
            return "已卸载应用，部分残留数据未能清理"
        case .clearedData: return "已清理所选数据（保留应用包）"
        case .blocked(let reason): return "已阻止：\(reason)"
        case .failed(let reason): return "失败：\(reason)"
        }
    }
}

struct BatchUninstallItemResult: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let outcome: BatchUninstallOutcome
    let detail: String?

    var title: String {
        detail.map { "\(name)：\(outcome.title)（\($0)）" } ?? "\(name)：\(outcome.title)"
    }
}

protocol BatchUninstallBackend: AnyObject, Sendable {
    var homeDirectory: URL { get }
    var allowedAppRoots: [URL] { get }
    func isAppRunning(bundleID: String?) -> Bool
    func trashItem(at url: URL) async throws
}

/// 移入废纸篓失败时给用户看的具体原因；由控制器放进结果的 detail 显示。
struct BatchUninstallTrashError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

final class ProcessBatchUninstallBackend: BatchUninstallBackend, @unchecked Sendable {
    typealias TrashHandler = (URL) throws -> Void
    /// nil 表示 Finder 已移走目标；非 nil 是失败原因说明。
    typealias FinderTrashHandler = (URL) -> String?
    /// nil 表示管理员授权删除成功；非 nil 是取消/失败原因。
    typealias PrivilegedTrashHandler = (URL) -> String?

    let homeDirectory: URL
    let allowedAppRoots: [URL]
    private let runningCheck: (String?) -> Bool
    private let trashHandler: TrashHandler
    private let finderTrash: FinderTrashHandler
    private let privilegedTrash: PrivilegedTrashHandler
    private let privilegedAllRoots: Bool

    init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        allowedAppRoots: [URL]? = nil,
        isRunning: @escaping (String?) -> Bool = { bundleID in
            guard let bundleID, !bundleID.isEmpty else { return false }
            return !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
        },
        trashItem: @escaping TrashHandler = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
        finderTrash: @escaping FinderTrashHandler = ProcessBatchUninstallBackend.defaultFinderTrash,
        privilegedTrash: PrivilegedTrashHandler? = nil
    ) {
        let standardizedHome = home.standardizedFileURL
        self.homeDirectory = standardizedHome
        self.allowedAppRoots = (allowedAppRoots ?? [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            standardizedHome.appendingPathComponent("Applications", isDirectory: true)
        ]).map { $0.standardizedFileURL }
        self.runningCheck = isRunning
        self.trashHandler = trashItem
        self.finderTrash = finderTrash
        self.privilegedAllRoots = privilegedTrash != nil
        self.privilegedTrash = privilegedTrash ?? { url in
            ProcessBatchUninstallBackend.defaultPrivilegedTrash(url, home: standardizedHome)
        }
    }

    func isAppRunning(bundleID: String?) -> Bool {
        runningCheck(bundleID)
    }

    func trashItem(at url: URL) async throws {
        let operation = self
        try await Task.detached(priority: .userInitiated) {
            try operation.trashItemSync(at: url)
        }.value
    }

    private func trashItemSync(at url: URL) throws {
        do {
            try trashHandler(url)
            return
        } catch {
            // 普通 FileManager/NSWorkspace 路径对 root 所有的 pkg 应用和 TCC
            // 容器可能因 App Management 拒绝；按安全顺序回退：
            // 1) 同卷直接移入用户废纸篓；2) 管理员授权暂存后由当前用户移入
            // 废纸篓；3) 对允许的一级应用包和 TCC 容器使用 Finder 删除。
            if tryDirectTrashMove(url) { return }
            if allowsPrivilegedTrash(url) {
                if let privilegedProblem = privilegedTrash(url) {
                    throw BatchUninstallTrashError(message: "管理员授权移动失败：\(privilegedProblem)")
                }
                guard !FileManager.default.fileExists(atPath: url.path) else {
                    throw BatchUninstallTrashError(message: "管理员操作后应用包仍在原位置。")
                }
                return
            }
            guard isFinderFallbackEligible(url) else {
                throw BatchUninstallTrashError(
                    message: error.localizedDescription.isEmpty ? "无法移到废纸篓。" : error.localizedDescription
                )
            }
            if let finderProblem = finderTrash(url) {
                throw BatchUninstallTrashError(
                    message: "普通删除失败（\(error.localizedDescription)）；Finder 回退失败：\(finderProblem)"
                )
            }
            guard !FileManager.default.fileExists(atPath: url.path) else {
                throw BatchUninstallTrashError(message: "Finder 返回成功但目标仍在原位置。")
            }
        }
    }

    private func allowsPrivilegedTrash(_ url: URL) -> Bool {
        let standardized = url.standardizedFileURL
        guard standardized.path.lowercased().hasSuffix(".app"),
              let values = try? standardized.resourceValues(forKeys: [.isSymbolicLinkKey]),
              values.isSymbolicLink != true,
              FileManager.default.fileExists(atPath: standardized.path) else { return false }
        let parent = standardized.deletingLastPathComponent()
            .resolvingSymlinksInPath().standardizedFileURL
        guard allowedAppRoots.contains(where: {
            $0.resolvingSymlinksInPath().standardizedFileURL.path == parent.path
        }) else { return false }
        if privilegedAllRoots { return true }
        let systemLanes = [
            "/Applications",
            homeDirectory.appendingPathComponent("Applications", isDirectory: true)
                .resolvingSymlinksInPath().standardizedFileURL.path
        ]
        return systemLanes.contains(parent.path)
    }

    private func isFinderFallbackEligible(_ url: URL) -> Bool {
        let standardized = url.standardizedFileURL
        guard standardized.path.hasPrefix("/"),
              let values = try? standardized.resourceValues(forKeys: [.isSymbolicLinkKey]),
              values.isSymbolicLink != true else { return false }
        let parent = standardized.deletingLastPathComponent()
            .resolvingSymlinksInPath().standardizedFileURL
        if standardized.path.lowercased().hasSuffix(".app") {
            for root in allowedAppRoots {
                let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
                if parent.path == resolvedRoot.path {
                    return FileManager.default.fileExists(atPath: standardized.path)
                }
            }
        }
        // Finder 也无法读取受 TCC 保护的容器内容；只在精确的一级容器目录
        // 路径上回退，与 CLI 的容器 Trash 边界一致。
        let protectedRoots = [
            "Library/Containers",
            "Library/Group Containers",
            "Library/Application Scripts"
        ]
        for relative in protectedRoots {
            let root = homeDirectory.appendingPathComponent(relative, isDirectory: true)
                .resolvingSymlinksInPath().standardizedFileURL
            if parent.path == root.path {
                return FileManager.default.fileExists(atPath: standardized.path)
            }
        }
        return false
    }

    /// 优先尝试同卷直接移入用户废纸篓：root 所有的应用包只需要父目录写权限，
    /// 容器目录也无需经过 NSWorkspace/TCC 包装。跨卷、符号链接或目标目录不安全
    /// 时返回 false，交给 Finder 回退处理。
    private func tryDirectTrashMove(_ url: URL) -> Bool {
        let source = url.standardizedFileURL
        guard source.path.hasPrefix("/"),
              let sourceValues = try? source.resourceValues(forKeys: [.isSymbolicLinkKey]),
              sourceValues.isSymbolicLink != true else { return false }
        let sourceParent = source.deletingLastPathComponent()
            .resolvingSymlinksInPath().standardizedFileURL
        let underHome = sourceParent.path == homeDirectory.resolvingSymlinksInPath().standardizedFileURL.path
            || sourceParent.path.hasPrefix(homeDirectory.resolvingSymlinksInPath().standardizedFileURL.path + "/")
        let underAllowedAppRoot = source.path.lowercased().hasSuffix(".app") && allowedAppRoots.contains {
            let root = $0.resolvingSymlinksInPath().standardizedFileURL
            return sourceParent.path == root.path
        }
        guard underHome || underAllowedAppRoot,
              FileManager.default.fileExists(atPath: source.path) else { return false }

        let trashDirectory = homeDirectory.appendingPathComponent(".Trash", isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: trashDirectory.path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              let trashValues = try? trashDirectory.resourceValues(forKeys: [.isSymbolicLinkKey]),
              trashValues.isSymbolicLink != true else { return false }
        let resolvedTrash = trashDirectory.resolvingSymlinksInPath().standardizedFileURL

        var sourceStat = stat()
        var trashStat = stat()
        guard lstat(source.path, &sourceStat) == 0, stat(resolvedTrash.path, &trashStat) == 0,
              sourceStat.st_dev == trashStat.st_dev else { return false }

        let baseName = source.lastPathComponent
        guard !baseName.isEmpty, baseName != ".", baseName != ".." else { return false }
        var destination = trashDirectory.appendingPathComponent(baseName)
        if FileManager.default.fileExists(atPath: destination.path) {
            let stamp = Int(Date().timeIntervalSince1970)
            let suffix = getpid()
            var attempt = 0
            repeat {
                attempt += 1
                let name = attempt == 1
                    ? "\(baseName).\(stamp).\(suffix)"
                    : "\(baseName).\(stamp).\(suffix).\(attempt)"
                destination = trashDirectory.appendingPathComponent(name)
            } while FileManager.default.fileExists(atPath: destination.path) && attempt < 100
            guard !FileManager.default.fileExists(atPath: destination.path) else { return false }
        }
        do {
            try FileManager.default.moveItem(at: source, to: destination)
            return !FileManager.default.fileExists(atPath: source.path)
                && FileManager.default.fileExists(atPath: destination.path)
        } catch {
            return false
        }
    }

    private struct ScriptRunResult {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    /// 使用临时文件承接 stdout/stderr，避免错误输出写满 64KB 管道后与
    /// waitUntilExit 形成死锁；读取有界上限，防止异常输出占用过多内存。
    nonisolated private static func runScriptProcess(
        executable: String, arguments: [String], stdin: String
    ) -> ScriptRunResult? {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mole-uninstall-\(UUID().uuidString)", isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil else {
            return nil
        }
        defer { try? FileManager.default.removeItem(at: directory) }
        let inputURL = directory.appendingPathComponent("stdin")
        let outputURL = directory.appendingPathComponent("stdout")
        let errorURL = directory.appendingPathComponent("stderr")
        guard (try? Data(stdin.utf8).write(to: inputURL)) != nil,
              FileManager.default.createFile(atPath: outputURL.path, contents: nil),
              FileManager.default.createFile(atPath: errorURL.path, contents: nil),
              let inputHandle = try? FileHandle(forReadingFrom: inputURL),
              let outputHandle = try? FileHandle(forWritingTo: outputURL),
              let errorHandle = try? FileHandle(forWritingTo: errorURL) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = inputHandle
        process.standardOutput = outputHandle
        process.standardError = errorHandle
        do {
            try process.run()
        } catch {
            try? inputHandle.close()
            try? outputHandle.close()
            try? errorHandle.close()
            return nil
        }
        process.waitUntilExit()
        try? inputHandle.close()
        try? outputHandle.close()
        try? errorHandle.close()
        let outputData = (try? Data(contentsOf: outputURL)) ?? Data()
        let errorData = (try? Data(contentsOf: errorURL)) ?? Data()
        return ScriptRunResult(
            status: process.terminationStatus,
            stdout: String(decoding: outputData.prefix(131_072), as: UTF8.self),
            stderr: String(decoding: errorData.prefix(65_536), as: UTF8.self)
        )
    }

    static let finderTrashScript = """
    on run argv
        with timeout of 120 seconds
            set targetItem to (POSIX file (item 1 of argv) as alias)
            tell application "Finder"
                delete targetItem
            end tell
        end timeout
    end run
    """

    /// Finder 删除应用包：作为用户权限运行，通过 argv 传路径，不拼接 shell。
    nonisolated static func defaultFinderTrash(_ url: URL) -> String? {
        let environment = ProcessInfo.processInfo.environment
        if environment["MOLE_TEST_NO_AUTH"] == "1" || environment["MOLE_TEST_MODE"] == "1" {
            return "测试模式禁止调用 Finder 删除。"
        }
        guard let run = runScriptProcess(
            executable: "/usr/bin/osascript", arguments: ["-", url.path], stdin: finderTrashScript
        ) else {
            return "无法启动 Finder 自动化。"
        }
        guard run.status == 0 else {
            let detail = run.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if detail.contains("-1743") || detail.localizedCaseInsensitiveContains("not authorized") {
                return "macOS 阻止了自动化控制 Finder；请在 系统设置 > 隐私与安全性 > 自动化 中允许本应用控制 Finder 后重试。"
            }
            if detail.contains("-128") || detail.localizedCaseInsensitiveContains("User canceled") {
                return "已取消 Finder 删除（管理员授权被取消或超时）。"
            }
            return detail.isEmpty ? "Finder 删除失败（退出码 \(run.status)）。" : detail
        }
        if FileManager.default.fileExists(atPath: url.path) {
            return "Finder 返回成功但应用包仍在原位置。"
        }
        return nil
    }

    /// root 所有/受 App Management 保护的应用包：弹出 macOS 管理员密码授权，
    /// 先把应用包跨入 `/Library/MoleTrashStaging` 下 root 所有的暂存目录，
    /// 再由当前用户身份移入其废纸篓；脚本、目标与身份全部通过 argv 传递。
    nonisolated static func defaultPrivilegedTrash(_ url: URL, home: URL) -> String? {
        let environment = ProcessInfo.processInfo.environment
        if environment["MOLE_TEST_NO_AUTH"] == "1" || environment["MOLE_TEST_MODE"] == "1" {
            return "测试模式禁止管理员授权删除。"
        }
        let target = url.standardizedFileURL
        guard target.path.hasPrefix("/"), target.path.lowercased().hasSuffix(".app"),
              !target.path.contains("\n"), !target.path.contains("..") else {
            return "应用路径不合法。"
        }
        var info = stat()
        guard lstat(target.path, &info) == 0 else { return "应用包不存在或无法读取。" }

        let appleScript = #"""
        on run argv
            set shellScript to item 1 of argv
            set targetPath to item 2 of argv
            set userUID to item 3 of argv
            set userGID to item 4 of argv
            set expectedDev to item 5 of argv
            set expectedIno to item 6 of argv
            set userHome to item 7 of argv
            set command to "/bin/sh -c " & quoted form of shellScript & " mole-trash " & quoted form of targetPath & " " & quoted form of userUID & " " & quoted form of userGID & " " & quoted form of expectedDev & " " & quoted form of expectedIno & " " & quoted form of userHome
            with timeout of 300 seconds
                do shell script command with administrator privileges
            end timeout
        end run
        """#
        let shellScript = #"""
        set -eu
        target=$1
        uid=$2
        gid=$3
        expected_dev=$4
        expected_ino=$5
        user_home=$6
        stage_root=/Library/MoleTrashStaging

        case "$uid" in ''|*[!0-9]*) echo "invalid uid" >&2; exit 60 ;; esac
        case "$gid" in ''|*[!0-9]*) echo "invalid gid" >&2; exit 60 ;; esac
        case "$expected_dev" in ''|*[!0-9]*) echo "invalid device" >&2; exit 60 ;; esac
        case "$expected_ino" in ''|*[!0-9]*) echo "invalid inode" >&2; exit 60 ;; esac
        case "$user_home" in /*) : ;; *) echo "invalid home" >&2; exit 60 ;; esac
        case "$user_home" in *..*) echo "invalid home" >&2; exit 60 ;; esac
        case "$target" in
            /Applications/*.app) source_root=/Applications ;;
            "$user_home"/Applications/*.app) source_root="$user_home/Applications" ;;
            *) echo "path not allowed" >&2; exit 61 ;;
        esac
        case "$target" in *..*) echo "invalid path" >&2; exit 61 ;; esac
        base=${target##*/}
        case "$base" in ''|*/*|.*) echo "invalid app name" >&2; exit 61 ;; esac
        parent=${target%/*}
        [ "$parent" = "$source_root" ] || { echo "nested app path not allowed" >&2; exit 61; }
        [ -d "$target" ] && [ ! -L "$target" ] || { echo "app is missing or a symlink" >&2; exit 62; }
        parent_phys=$(cd -P "$source_root" 2>/dev/null && pwd -P) || exit 63
        [ "$parent_phys" = "$source_root" ] || { echo "source root is not physical" >&2; exit 63; }
        actual_dev=$(/usr/bin/stat -f %d "$parent_phys/$base" 2>/dev/null) || exit 64
        actual_ino=$(/usr/bin/stat -f %i "$parent_phys/$base" 2>/dev/null) || exit 64
        [ "$actual_dev" = "$expected_dev" ] && [ "$actual_ino" = "$expected_ino" ] || { echo "app changed after review" >&2; exit 64; }
        trash="$user_home/.Trash"
        [ -d "$trash" ] && [ ! -L "$trash" ] || { echo "user Trash unavailable" >&2; exit 65; }
        home_phys=$(cd -P "$user_home" 2>/dev/null && pwd -P) || exit 65
        trash_phys=$(cd -P "$trash" 2>/dev/null && pwd -P) || exit 65
        [ "$trash_phys" = "$home_phys/.Trash" ] || { echo "user Trash is not physical" >&2; exit 65; }

        [ ! -L "$stage_root" ] || { echo "staging root is a symlink" >&2; exit 66; }
        /bin/mkdir -p "$stage_root" || exit 66
        /usr/sbin/chown 0:0 "$stage_root" || exit 66
        /bin/chmod -N "$stage_root" || exit 66
        /bin/chmod 711 "$stage_root" || exit 66
        [ "$(/usr/bin/stat -f '%u:%Lp' "$stage_root" 2>/dev/null)" = "0:711" ] || { echo "staging root unsafe" >&2; exit 66; }
        /usr/bin/find "$stage_root" -mindepth 1 -maxdepth 1 -type d -name 'item.*' -empty -exec /bin/rmdir {} \; 2>/dev/null || true
        stage=$(/usr/bin/mktemp -d "$stage_root/item.XXXXXX") || exit 67
        case "$stage" in "$stage_root"/item.*) : ;; *) echo "staging directory invalid" >&2; exit 67 ;; esac
        [ -d "$stage" ] && [ ! -L "$stage" ] || exit 67
        stage_dev=$(/usr/bin/stat -f %d "$stage" 2>/dev/null) || exit 67
        [ "$stage_dev" = "$actual_dev" ] || { /bin/rmdir "$stage" 2>/dev/null || true; echo "cross-volume staging refused" >&2; exit 68; }

        cd -P "$parent_phys" || exit 69
        [ "$(pwd -P)" = "$parent_phys" ] || exit 69
        # 紧邻 mv 前重检目标身份，缩短管理员校验后的替换窗口。
        [ -d "./$base" ] && [ ! -L "./$base" ] || { /bin/rmdir "$stage" 2>/dev/null || true; echo "app changed before move" >&2; exit 64; }
        move_dev=$(/usr/bin/stat -f %d "./$base" 2>/dev/null) || { /bin/rmdir "$stage" 2>/dev/null || true; exit 64; }
        move_ino=$(/usr/bin/stat -f %i "./$base" 2>/dev/null) || { /bin/rmdir "$stage" 2>/dev/null || true; exit 64; }
        [ "$move_dev" = "$actual_dev" ] && [ "$move_ino" = "$actual_ino" ] || { /bin/rmdir "$stage" 2>/dev/null || true; echo "app changed after review" >&2; exit 64; }
        /bin/mv -h -n "./$base" "$stage/$base" || { /bin/rmdir "$stage" 2>/dev/null || true; echo "cannot move app to staging" >&2; exit 70; }
        if [ -e "./$base" ] || [ -L "./$base" ]; then
            /bin/mv -h -n "$stage/$base" "./$base" 2>/dev/null || true
            /bin/rmdir "$stage" 2>/dev/null || true
            echo "staging move incomplete" >&2
            exit 70
        fi
        staged_dev=$(/usr/bin/stat -f %d "$stage/$base" 2>/dev/null) || { echo "staged item unreadable; preserved at: $stage/$base" >&2; exit 64; }
        staged_ino=$(/usr/bin/stat -f %i "$stage/$base" 2>/dev/null) || { echo "staged item unreadable; preserved at: $stage/$base" >&2; exit 64; }
        if [ "$staged_dev" != "$actual_dev" ] || [ "$staged_ino" != "$actual_ino" ]; then
            echo "staged item identity mismatch; preserved at: $stage/$base" >&2
            exit 72
        fi
        # 不做递归 chown，避免大量文件被沙箱策略拒绝；只把应用包跨入
        # root 所有的暂存目录，并开放该随机暂存目录让当前用户身份完成
        # 同卷移入废纸篓。
        /bin/chmod 0777 "$stage" || { echo "cannot hand staging directory to user; preserved at: $stage/$base" >&2; exit 71; }
        printf 'STAGE=%s\n' "$stage/$base"
        """#
        guard let run = runScriptProcess(
            executable: "/usr/bin/osascript",
            arguments: ["-", shellScript, target.path, String(getuid()), String(getgid()),
                        String(info.st_dev), String(info.st_ino), home.standardizedFileURL.path],
            stdin: appleScript
        ) else { return "无法启动管理员授权。" }
        guard run.status == 0 else {
            let detail = run.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if detail.contains("User canceled") || detail.contains("-128") {
                return "已取消管理员授权。"
            }
            return detail.isEmpty ? "管理员授权失败（退出码 \(run.status)）。" : detail
        }
        guard let stageLine = run.stdout.split(whereSeparator: \.isNewline)
            .first(where: { $0.hasPrefix("STAGE=") }) else {
            return "管理员暂存结果异常。"
        }
        let stagePath = String(stageLine.dropFirst("STAGE=".count))
        guard stagePath.hasPrefix("/Library/MoleTrashStaging/item."),
              FileManager.default.fileExists(atPath: stagePath) else {
            return "管理员暂存结果异常。"
        }
        if let problem = moveStagedItemToUserTrash(stagedPath: stagePath, home: home) {
            return problem
        }
        if FileManager.default.fileExists(atPath: target.path) {
            return "管理员操作后应用包仍在原位置。"
        }
        return nil
    }

    /// 管理员把应用包跨入 root 所有的暂存目录后，由当前用户身份完成最后一段
    /// 同卷移入废纸篓；保留 root 原所有权，不递归 chown。
    nonisolated private static func moveStagedItemToUserTrash(stagedPath: String, home: URL) -> String? {
        let fm = FileManager.default
        let stagedURL = URL(fileURLWithPath: stagedPath)
        guard let values = try? stagedURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink != true else {
            return "暂存应用包不可用。"
        }
        let trash = home.standardizedFileURL.appendingPathComponent(".Trash", isDirectory: true)
        let resolvedHome = home.standardizedFileURL.resolvingSymlinksInPath()
        let resolvedTrash = trash.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: trash.path, isDirectory: &isDirectory), isDirectory.boolValue,
              let trashValues = try? trash.resourceValues(forKeys: [.isSymbolicLinkKey]),
              trashValues.isSymbolicLink != true,
              resolvedTrash.path == resolvedHome.appendingPathComponent(".Trash").path else {
            return "用户废纸篓不可用，暂存路径：\(stagedPath)"
        }
        var stagedStat = stat()
        var trashStat = stat()
        guard lstat(stagedPath, &stagedStat) == 0, stat(resolvedTrash.path, &trashStat) == 0,
              stagedStat.st_dev == trashStat.st_dev else {
            return "暂存与废纸篓不在同一卷，暂存路径：\(stagedPath)"
        }
        let baseName = stagedURL.lastPathComponent
        guard !baseName.isEmpty, !baseName.contains("/") else {
            return "暂存名称异常：\(stagedPath)"
        }
        var destination = trash.appendingPathComponent(baseName)
        if fm.fileExists(atPath: destination.path) {
            let stamp = Int(Date().timeIntervalSince1970)
            let stem = URL(fileURLWithPath: baseName).deletingPathExtension().lastPathComponent
            var attempt = 1
            repeat {
                let suffix = attempt == 1 ? "" : " \(attempt)"
                destination = trash.appendingPathComponent("\(stem) \(stamp)\(suffix).app")
                attempt += 1
            } while fm.fileExists(atPath: destination.path) && attempt <= 100
            guard !fm.fileExists(atPath: destination.path) else {
                return "废纸篓目标名称不可用，暂存路径：\(stagedPath)"
            }
        }
        do {
            try fm.moveItem(at: stagedURL, to: destination)
            guard !fm.fileExists(atPath: stagedPath), fm.fileExists(atPath: destination.path) else {
                return "移入废纸篓未完成，暂存路径：\(stagedPath)"
            }
            return nil
        } catch {
            return "移入废纸篓失败（\(error.localizedDescription)），暂存路径：\(stagedPath)"
        }
    }
}

final class PreviewBatchUninstallBackend: BatchUninstallBackend, @unchecked Sendable {
    let homeDirectory = URL(fileURLWithPath: "/Users/example", isDirectory: true)
    let allowedAppRoots = [URL(fileURLWithPath: "/Applications", isDirectory: true)]

    func isAppRunning(bundleID: String?) -> Bool { false }

    func trashItem(at url: URL) async throws {
        throw CocoaError(.fileWriteNoPermission)
    }
}

/// F020 · 批量卸载与仅清理数据真实控制器。
///
/// - 仅对已选应用生成计划，逐项选择「卸载并清理所选数据」或「仅清理数据（保留程序）」；
/// - 数据候选来自只读残留检查，且执行前再次校验家目录固定类别路径；
/// - 逐项确认后才能执行；只把应用包和/或所选数据移到废纸篓；
/// - 系统应用路径、正在运行的应用、符号链接逃逸与共享数据目标一律阻止。
@MainActor
final class BatchUninstallController: ObservableObject {
    typealias RemnantScanner = @Sendable (String, String?) -> AppRemnantAudit.Report

    @Published private(set) var apps: [InstalledApp]
    @Published private(set) var selectedAppIDs: Set<String> = []
    @Published private(set) var modes: [String: UninstallBatchPlanner.Mode] = [:]
    @Published private(set) var findingsByApp: [String: [AppRemnantAudit.Finding]] = [:]
    @Published private(set) var selectedTargets: [String: Set<String>] = [:]
    @Published private(set) var confirmedAppIDs: Set<String> = []
    @Published private(set) var results: [String: BatchUninstallItemResult] = [:]
    @Published private(set) var lastMessage: String?

    private let backend: BatchUninstallBackend
    private let scanner: RemnantScanner

    init(
        apps: [InstalledApp],
        backend: BatchUninstallBackend = ProcessBatchUninstallBackend(),
        scanner: @escaping RemnantScanner = { name, bundleID in
            AppRemnantAudit.local(name: name, bundleID: bundleID)
        }
    ) {
        self.apps = apps
        self.backend = backend
        self.scanner = scanner
    }

    func updateApps(_ apps: [InstalledApp]) {
        self.apps = apps
        let ids = Set(apps.map(\.id))
        selectedAppIDs.formIntersection(ids)
        modes = modes.filter { ids.contains($0.key) }
        findingsByApp = findingsByApp.filter { ids.contains($0.key) }
        selectedTargets = selectedTargets.filter { ids.contains($0.key) }
        confirmedAppIDs.formIntersection(ids)
        results = results.filter { ids.contains($0.key) }
    }

    func setSelected(_ selected: Bool, for appID: String) {
        if selected { selectedAppIDs.insert(appID) } else { selectedAppIDs.remove(appID) }
    }

    func setMode(_ mode: UninstallBatchPlanner.Mode, for appID: String) {
        modes[appID] = mode
    }

    func mode(for appID: String) -> UninstallBatchPlanner.Mode {
        modes[appID] ?? .removeAppAndSelectedData
    }

    func setConfirmed(_ confirmed: Bool, for appID: String) {
        if confirmed { confirmedAppIDs.insert(appID) } else { confirmedAppIDs.remove(appID) }
    }

    func isConfirmed(_ appID: String) -> Bool {
        confirmedAppIDs.contains(appID)
    }

    func toggleTarget(_ path: String, for appID: String) {
        var targets = selectedTargets[appID] ?? []
        if targets.contains(path) { targets.remove(path) } else { targets.insert(path) }
        selectedTargets[appID] = targets
    }

    func isTargetSelected(_ path: String, for appID: String) -> Bool {
        selectedTargets[appID]?.contains(path) == true
    }

    func loadCandidates(_ report: AppRemnantAudit.Report, for appID: String) {
        findingsByApp[appID] = report.findings
        let paths = Set(report.findings.map(\.path))
        selectedTargets[appID] = (selectedTargets[appID] ?? []).intersection(paths)
        results.removeValue(forKey: appID)
    }

    func scanRemnants(for appID: String) async -> AppRemnantAudit.Report? {
        guard let app = apps.first(where: { $0.id == appID }) else { return nil }
        let name = app.name
        let bundleID = UninstallAuditSubject(app).bundleID
        let scanner = self.scanner
        let report = await Task.detached(priority: .utility) {
            scanner(name, bundleID)
        }.value
        loadCandidates(report, for: appID)
        return report
    }

    func configureForPreview() {
        selectedAppIDs = Set(apps.map(\.id))
        for app in apps {
            modes[app.id] = .removeAppAndSelectedData
            let key = UninstallAuditSubject(app).bundleID ?? app.name
            let findings = [
                AppRemnantAudit.Finding(
                    id: "Library/Caches/\(key)",
                    category: "缓存",
                    path: "Library/Caches/\(key)",
                    confidence: .bundleIDExact,
                    isDirectory: true
                ),
                AppRemnantAudit.Finding(
                    id: "Library/Application Support/\(app.name)",
                    category: "应用支持",
                    path: "Library/Application Support/\(app.name)",
                    confidence: .nameOnly,
                    isDirectory: true
                )
            ]
            findingsByApp[app.id] = findings
            selectedTargets[app.id] = Set(findings.map(\.path))
            confirmedAppIDs.insert(app.id)
        }
    }

    func plan() -> UninstallBatchPlanner.Plan {
        let selectedApps = apps.filter { selectedAppIDs.contains($0.id) }
        let requests = selectedApps.map { app -> UninstallBatchPlanner.Request in
            let findings = findingsByApp[app.id] ?? []
            let selected = selectedTargets[app.id] ?? []
            let dataTargets = findings.map(\.path).filter { selected.contains($0) }
            return UninstallBatchPlanner.Request(
                name: app.name,
                appPath: app.path,
                bundleID: UninstallAuditSubject(app).bundleID,
                mode: mode(for: app.id),
                dataTargets: dataTargets,
                isConfirmed: isConfirmed(app.id)
            )
        }
        return UninstallBatchPlanner.makePlan(requests)
    }

    /// 通过共享操作队列执行批量卸载：与清理、优化、更新等独占操作互斥排队。
    func executeQueued() async -> [String: BatchUninstallItemResult] {
        var output: [String: BatchUninstallItemResult] = [:]
        _ = await OperationQueueCenterController.shared.enqueue(
            kind: .uninstall,
            title: "批量卸载与仅清理数据"
        ) { @MainActor in
            output = await self.execute()
            if output.isEmpty {
                return .skipped(self.lastMessage ?? "批量计划尚未就绪。")
            }
            return .completed("已处理 \(output.count) 个应用")
        }
        return output
    }

    @discardableResult
    func execute() async -> [String: BatchUninstallItemResult] {
        let selectedApps = apps.filter { selectedAppIDs.contains($0.id) }
        let plan = plan()
        guard plan.canProceed else {
            let issue = plan.batchIssues.first?.message
                ?? plan.items.compactMap { $0.issues.first?.message }.first
                ?? "批量计划尚未就绪，请逐项确认并选择数据目标。"
            lastMessage = issue
            return [:]
        }
        lastMessage = nil
        var newResults: [String: BatchUninstallItemResult] = [:]
        for (app, item) in zip(selectedApps, plan.items) {
            let result = await execute(app: app, item: item)
            newResults[app.id] = result
            results[app.id] = result
        }
        return newResults
    }

    private func execute(app: InstalledApp, item: UninstallBatchPlanner.Item) async -> BatchUninstallItemResult {
        guard item.isReady else {
            return BatchUninstallItemResult(
                id: app.id,
                name: app.name,
                outcome: .blocked(item.issues.map(\.message).joined(separator: " ")),
                detail: nil
            )
        }
        let appURL = URL(fileURLWithPath: item.appPath).standardizedFileURL
        if !isAllowedAppPath(appURL) {
            return BatchUninstallItemResult(
                id: app.id,
                name: app.name,
                outcome: .blocked("应用包不在允许的应用程序目录内。"),
                detail: nil
            )
        }
        if backend.isAppRunning(bundleID: item.bundleID) {
            return BatchUninstallItemResult(
                id: app.id,
                name: app.name,
                outcome: .blocked("应用正在运行，请先退出后再操作。"),
                detail: nil
            )
        }
        var dataURLs: [URL] = []
        for relative in item.dataTargets {
            guard let url = safeDataURL(relative) else {
                return BatchUninstallItemResult(
                    id: app.id,
                    name: app.name,
                    outcome: .blocked("所选数据目标不在允许的用户数据目录内。"),
                    detail: nil
                )
            }
            dataURLs.append(url)
        }

        if item.mode == .clearDataOnly {
            let failedData = await trash(dataURLs)
            if failedData.isEmpty {
                return BatchUninstallItemResult(id: app.id, name: app.name, outcome: .clearedData, detail: nil)
            }
            return BatchUninstallItemResult(
                id: app.id,
                name: app.name,
                outcome: .failed("部分数据清理失败（\(failedData.count) 项），应用包未移除。"),
                detail: failedData.joined(separator: "、")
            )
        }

        guard FileManager.default.fileExists(atPath: appURL.path) else {
            return BatchUninstallItemResult(
                id: app.id,
                name: app.name,
                outcome: .blocked("应用包不存在，可能已被移除。"),
                detail: nil
            )
        }
        do {
            try await backend.trashItem(at: appURL)
        } catch {
            let appError = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            return BatchUninstallItemResult(
                id: app.id,
                name: app.name,
                outcome: .failed("应用包未能移到废纸篓。"),
                detail: appError.isEmpty ? nil : appError
            )
        }
        let failedData = await trash(dataURLs)
        if failedData.isEmpty {
            return BatchUninstallItemResult(id: app.id, name: app.name, outcome: .removedAppAndData, detail: nil)
        }
        return BatchUninstallItemResult(
            id: app.id, name: app.name,
            outcome: .removedAppWithDataFailures(failedData),
            detail: "未清理：" + failedData.joined(separator: "、")
        )
    }

    private func trash(_ urls: [URL]) async -> [String] {
        var failed: [String] = []
        for url in urls {
            do {
                try await backend.trashItem(at: url)
            } catch {
                failed.append(url.lastPathComponent)
            }
        }
        return failed
    }

    private func isAllowedAppPath(_ url: URL) -> Bool {
        let path = url.path
        guard path.hasSuffix(".app"), !path.contains("/../"), !path.contains("/./") else { return false }
        if let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]),
           values.isSymbolicLink == true {
            return false
        }
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        for root in backend.allowedAppRoots {
            let rootStandard = root.standardizedFileURL
            let rootResolved = root.resolvingSymlinksInPath().standardizedFileURL
            let roots = [rootStandard.path, rootResolved.path]
            if roots.contains(where: { parent.path == $0 || parent.path.hasPrefix($0 + "/") }) {
                return true
            }
        }
        return false
    }

    private static let allowedDataPrefixes = [
        "Library/Application Support/",
        "Library/Caches/",
        "Library/Preferences/",
        "Library/Logs/",
        "Library/Saved Application State/",
        "Library/Containers/",
        "Library/HTTPStorages/",
        "Library/WebKit/"
    ]

    private func safeDataURL(_ relative: String) -> URL? {
        if relative.hasPrefix(AppRemnantAudit.tempCachePrefix) || relative.hasPrefix(AppRemnantAudit.tempDirectoryPrefix) {
            let isCache = relative.hasPrefix(AppRemnantAudit.tempCachePrefix)
            let prefix = isCache ? AppRemnantAudit.tempCachePrefix : AppRemnantAudit.tempDirectoryPrefix
            let name = String(relative.dropFirst(prefix.count))
            guard !name.isEmpty, !name.contains("/"), name != ".", name != "..", !name.contains(".."),
                  !name.utf8.contains(0) else { return nil }
            let root = isCache
                ? AppRemnantAudit.darwinUserCacheDirectory()
                : URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            guard let root else { return nil }
            let standardizedRoot = root.standardizedFileURL
            if let values = try? standardizedRoot.resourceValues(forKeys: [.isSymbolicLinkKey]),
               values.isSymbolicLink == true { return nil }
            let url = standardizedRoot.appendingPathComponent(name).standardizedFileURL
            guard url.deletingLastPathComponent().path == standardizedRoot.path else { return nil }
            if let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]),
               values.isSymbolicLink == true { return nil }
            return url
        }
        guard let prefix = Self.allowedDataPrefixes.first(where: { relative.hasPrefix($0) }),
              relative.count > prefix.count else { return nil }
        let home = backend.homeDirectory.standardizedFileURL
        let homePath = home.path.hasSuffix("/") ? String(home.path.dropLast()) : home.path
        let url = home.appendingPathComponent(relative).standardizedFileURL
        guard url.path.hasPrefix(homePath + "/") else { return nil }
        let categoryRoot = home.appendingPathComponent(String(prefix.dropLast()), isDirectory: true)
        if let values = try? categoryRoot.resourceValues(forKeys: [.isSymbolicLinkKey]),
           values.isSymbolicLink == true {
            return nil
        }
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let categoryResolved = categoryRoot.resolvingSymlinksInPath().standardizedFileURL
        let homeResolved = home.resolvingSymlinksInPath().standardizedFileURL
        guard categoryResolved.path == homeResolved.path
                || categoryResolved.path.hasPrefix(homeResolved.path + "/") else {
            return nil
        }
        guard parent.path == categoryResolved.path || parent.path.hasPrefix(categoryResolved.path + "/") else {
            return nil
        }
        return url
    }
}
