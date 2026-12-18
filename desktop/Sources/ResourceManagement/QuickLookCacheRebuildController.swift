import Combine
import Foundation

@MainActor
protocol QuickLookCacheRebuildBackend: AnyObject {
    func rebuildThumbnails() -> QuickLookCacheRebuildController.Outcome
    func rebuildIcons() -> QuickLookCacheRebuildController.Outcome
}

/// F150 / F151 · 快速查看与图标服务缓存真实重建控制器。
///
/// - 快速查看：把固定缩略图缓存目录移到废纸篓，并调用 `/usr/bin/qlmanage -r cache` 与 `qlmanage -r`；
/// - 图标服务：把两个固定图标缓存目录移到废纸篓，再重启 Dock 让图标刷新；
/// - 只处理用户 `~/Library/Caches` 下的固定目标，符号链接拒绝；不删除个人文件；结果逐项报告。
@MainActor
final class QuickLookCacheRebuildController: ObservableObject {
    static let shared = QuickLookCacheRebuildController()

    enum Action: String, CaseIterable, Identifiable, Equatable, Sendable {
        case thumbnails
        case icons

        var id: String { rawValue }

        var title: String {
            switch self {
            case .thumbnails: return "重建快速查看缓存"
            case .icons: return "重建图标服务缓存"
            }
        }
    }

    enum Outcome: Equatable, Sendable {
        case completed
        case skipped(String)
        case failed(String)

        var title: String {
            switch self {
            case .completed: return "已完成"
            case .skipped(let reason): return "跳过：\(reason)"
            case .failed(let reason): return "失败：\(reason)"
            }
        }
    }

    @Published private(set) var outcomes: [Action: Outcome] = [:]

    private let backend: QuickLookCacheRebuildBackend

    init(backend: QuickLookCacheRebuildBackend = ProcessQuickLookCacheRebuildBackend()) {
        self.backend = backend
    }

    @discardableResult
    func run(_ action: Action) -> Outcome {
        let outcome: Outcome
        switch action {
        case .thumbnails: outcome = backend.rebuildThumbnails()
        case .icons: outcome = backend.rebuildIcons()
        }
        outcomes[action] = outcome
        return outcome
    }

    func outcome(for action: Action) -> Outcome? {
        outcomes[action]
    }

    func reset() {
        outcomes.removeAll()
    }
}

@MainActor
final class ProcessQuickLookCacheRebuildBackend: QuickLookCacheRebuildBackend {
    typealias CommandRunner = (_ executable: String, _ arguments: [String]) -> (status: Int32, stderr: String)?
    typealias TrashHandler = (_ url: URL) throws -> Void

    private let home: URL
    private let runner: CommandRunner
    private let trashItem: TrashHandler
    private let qlmanagePath = "/usr/bin/qlmanage"
    private let killallPath = "/usr/bin/killall"
    private let fileManager = FileManager.default

    init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        runner: @escaping CommandRunner = ProcessQuickLookCacheRebuildBackend.defaultRunner,
        trashItem: @escaping TrashHandler = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) {
        self.home = home.standardizedFileURL
        self.runner = runner
        self.trashItem = trashItem
    }

    func rebuildThumbnails() -> QuickLookCacheRebuildController.Outcome {
        let cache = cacheURL("com.apple.QuickLook.thumbnailcache")
        let thumbTrash = trashIfExists(cache)
        if let failure = thumbTrash.failure { return failure }
        guard let cacheResult = runner(qlmanagePath, ["-r", "cache"]),
              cacheResult.status == 0 else {
            return .failed("刷新快速查看缓存失败，请稍后重试。")
        }
        guard let generators = runner(qlmanagePath, ["-r"]),
              generators.status == 0 else {
            return .failed("刷新快速查看预览生成器失败，请稍后重试。")
        }
        return .completed
    }

    func rebuildIcons() -> QuickLookCacheRebuildController.Outcome {
        let targets = [
            cacheURL("com.apple.iconservices.store"),
            cacheURL("com.apple.iconservices")
        ]
        var trashed = 0
        for target in targets {
            let result = trashIfExists(target)
            if let failure = result.failure { return failure }
            if result.trashed { trashed += 1 }
        }
        guard trashed > 0 else {
            return .skipped("未发现图标服务缓存")
        }
        guard let result = runner(killallPath, ["Dock"]) else {
            return .failed("无法启动系统命令刷新图标，请稍后重试。")
        }
        if result.status == 0 || result.stderr.localizedCaseInsensitiveContains("No matching processes") {
            return .completed
        }
        return .failed("重启程序坞刷新图标失败，请稍后重试。")
    }

    private func cacheURL(_ name: String) -> URL {
        home.appendingPathComponent("Library/Caches/\(name)", isDirectory: true)
    }

    private func trashIfExists(_ url: URL) -> (trashed: Bool, failure: QuickLookCacheRebuildController.Outcome?) {
        guard fileManager.fileExists(atPath: url.path) else { return (false, nil) }
        if let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]),
           values.isSymbolicLink == true {
            return (false, .failed("缓存目录为符号链接（\(url.lastPathComponent)），已拒绝处理。"))
        }
        do {
            try trashItem(url)
            return (true, nil)
        } catch {
            return (false, .failed("无法把 \(url.lastPathComponent) 移到废纸篓，请检查权限。"))
        }
    }

    nonisolated private static func defaultRunner(executable: String, arguments: [String]) -> (status: Int32, stderr: String)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let errPipe = Pipe()
        process.standardOutput = Pipe()
        process.standardError = errPipe
        do {
            try process.run()
        } catch {
            return nil
        }
        process.waitUntilExit()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        return (process.terminationStatus, String(data: errData, encoding: .utf8) ?? "")
    }
}
