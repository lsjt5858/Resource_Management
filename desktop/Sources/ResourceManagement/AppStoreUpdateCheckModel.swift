import Combine
import Foundation
import ResourceCore
import SwiftUI

/// F034 · 更新检测与忽略/恢复的可观察状态机。
///
/// 与 ``BundleScanModel`` 同一先例：可变状态不放在未挂载即可能静默丢写的
/// SwiftUI `@State` 里，而是收敛到本可注入对象。页面只做面板与渲染，所有
/// 结论、忙碌态、规则镜像与代次取消守卫都由本状态机持有。
///
/// - 生产路径不传 `transport`，使用官方固定 HTTPS 客户端；注入传输仅用于离屏验收。
/// - 页面可触发受限的批量版本核对；读取结果本身不下载、不安装。
@MainActor
internal final class AppStoreUpdateCheckModel: ObservableObject {
    @Published private(set) var local: LocalMASApp?
    @Published private(set) var outcome: AppStoreUpdateOutcome = .notSelected
    @Published private(set) var busy = false
    @Published private(set) var cancelled = false
    @Published private(set) var ignoredSet = AppStoreUpdateIgnoreSet()
    @Published var saveMessage: String?
    struct Check {
        let local: LocalMASApp
        let outcome: AppStoreUpdateOutcome
        var product: UpdateProduct? = nil
        var download: URL? = nil
    }
    @Published private(set) var batchBusy = false
    private var scanJob: Task<Void, Never>?
    private var scanTicket = UUID()
    @Published private(set) var checks: [String: Check] = [:]
    @Published private(set) var picked: [String: LocalMASApp] = [:]
    @Published private(set) var readErrors: [String: AppStoreUpdateUnavailable] = [:]

    private var preferences: AppStoreUpdateIgnorePreferences?
    private var job: Task<Void, Never>?
    private var generation = UUID()
    private let transport: AppStoreLookupTransport?

    init(
        transport: AppStoreLookupTransport? = nil,
        preferences: AppStoreUpdateIgnorePreferences? = nil,
        local: LocalMASApp? = nil
    ) {
        self.transport = transport
        self.preferences = preferences
        self.local = local
        if let local {
            outcome = .selectedLocally(local)
            picked[local.bundlePath] = local
        }
        if let preferences {
            ignoredSet = preferences.rules
        }
    }

    /// 页面挂载时惰性接入专用偏好封装：已持有注入实例（隔离 suite）时直接返回，
    /// 不构造默认实例、不读默认偏好；仅生产路径在此才构造默认实例。
    func ensurePreferences() {
        if let preferences {
            ignoredSet = preferences.reload() ?? AppStoreUpdateIgnoreSet()
            return
        }
        let store = AppStoreUpdateIgnorePreferences()
        preferences = store
        ignoredSet = store.rules
    }

    /// 当前结论命中的忽略规则；只对「已确认有更高版本」的结论匹配。
    var matchedRule: AppStoreUpdateIgnoreRule? {
        ignoredSet.matchedRule(for: outcome)
    }

    /// 全部已隐藏规则（列表展示用）；顺序与持久化集合一致。
    var allRules: [AppStoreUpdateIgnoreRule] { ignoredSet.rules }

    private nonisolated static func probe(_ app: LocalMASApp, store: any AppStoreLookupTransport) async -> Check {
        if !app.masReceiptPresent, let product = UpdateProduct(bundleID: app.bundleID) {
            do {
                let review = try await product.lookup(app)
                return Check(local: app, outcome: review.outcome, product: product, download: review.download)
            } catch {
                return Check(local: app, outcome: .unavailable((error as? AppStoreUpdateUnavailable) ?? .networkFailure), product: product)
            }
        }
        let value = await AppStoreUpdateChecker.check(local: app, transport: store)
        return Check(local: app, outcome: value)
    }

    /// Only receipt-backed Store apps and exact public catalog identities are checked automatically.
    /// A per-window cache survives tab switches; explicit refresh checks every eligible installation again.
    @discardableResult
    func scan(_ apps: [InstalledApp], force: Bool = false,
              record: @escaping (AppStoreUpdateOutcome, LocalMASApp?) -> Void = { _, _ in }) -> Task<Void, Never>? {
        stopScan()
        guard !busy, !apps.isEmpty else { return nil }
        let ticket = scanTicket
        let store = transport ?? AppStoreLookupHTTPClient()
        let seen = checks
        batchBusy = true
        let task = Task { @MainActor in
            defer { if scanTicket == ticket { batchBusy = false; scanJob = nil } }
            let candidates = await Task.detached(priority: .utility) {
                apps.compactMap { row -> LocalMASApp? in
                    guard case .success(let local) = AppStoreUpdateBundleReader.read(at: URL(fileURLWithPath: row.path)),
                          local.masReceiptPresent || UpdateProduct(bundleID: local.bundleID) != nil,
                          force || seen[row.path]?.local != local else { return nil }
                    return local
                }
            }.value
            guard !Task.isCancelled, scanTicket == ticket else { return }
            await withTaskGroup(of: Check.self) { group in
                var iterator = candidates.makeIterator()
                for _ in 0..<4 {
                    if let local = iterator.next() { group.addTask { await Self.probe(local, store: store) } }
                }
                while let check = await group.next() {
                    guard !Task.isCancelled, scanTicket == ticket else { group.cancelAll(); return }
                    if case .success(check.local) = AppStoreUpdateBundleReader.read(at: URL(fileURLWithPath: check.local.bundlePath)) {
                        checks[check.local.bundlePath] = check
                        record(check.outcome, check.local)
                    }
                    if let local = iterator.next() { group.addTask { await Self.probe(local, store: store) } }
                }
            }
        }
        scanJob = task
        return task
    }

    func stopScan() {
        scanTicket = UUID()
        scanJob?.cancel()
        scanJob = nil
        batchBusy = false
    }

    /// 单个应用的显式重查入口；与批量检查共用版本判断。
    /// 发起即 `stop()` 取消旧任务，以代次票据 `ticket` 丢弃忙期/取消后的过时结果。
    /// 恢复忽略规则后不会自动调用本方法，重检测只能由用户再次点击查询发起。
    @discardableResult
    func refresh() -> Task<Void, Never>? {
        guard let local else { return nil }
        stop()
        cancelled = false
        let ticket = generation
        busy = true
        saveMessage = nil
        // 发起重查即清掉旧结果，避免 busy/取消期间页面残留上一次结论被误操作。
        outcome = .selectedLocally(local)
        checks[local.bundlePath] = nil
        let task = Task { @MainActor in
            guard self.generation == ticket else { return }
            let check = await Self.probe(local, store: self.transport ?? AppStoreLookupHTTPClient())
            guard self.generation == ticket else { return }
            self.busy = false
            self.job = nil
            self.outcome = check.outcome
            self.checks[local.bundlePath] = check
        }
        job = task
        return task
    }

    /// 面板选定成功后的回写；读取失败清掉旧条目，禁止再拿上一个 App 发起查询。
    func applyRead(_ result: Result<LocalMASApp, AppStoreUpdateUnavailable>) {
        switch result {
        case .success(let app):
            local = app
            if let previous = checks[app.bundlePath], previous.local == app {
                outcome = previous.outcome
            } else {
                checks[app.bundlePath] = nil
                outcome = .selectedLocally(app)
            }
        case .failure(let reason):
            local = nil
            outcome = .unavailable(reason)
        }
    }

    /// Read the selected installation before every lookup. A failed read never queries the previous app.
    @discardableResult
    func check(at path: String) -> Task<Void, Never>? {
        guard !busy else { return nil }
        cancelled = false
        let result = AppStoreUpdateBundleReader.read(at: URL(fileURLWithPath: path))
        readErrors[path] = nil
        if case .failure(let reason) = result { checks[path] = nil; readErrors[path] = reason }
        applyRead(result)
        return refresh()
    }

    /// Only reopen bundles with a previous explicit lookup; never contact the store here.
    func revalidateChecks() {
        for (path, check) in checks {
            let current = AppStoreUpdateBundleReader.read(at: URL(fileURLWithPath: path))
            guard current != .success(check.local) else { continue }
            checks[path] = nil
            if local?.bundlePath == path { applyRead(current) }
        }
    }

    func ignore(_ checked: Check) {
        guard !busy, checked.product == nil, checks[checked.local.bundlePath]?.local == checked.local else { return }
        let read = AppStoreUpdateBundleReader.read(at: URL(fileURLWithPath: checked.local.bundlePath))
        if case .failure(let reason) = read {
            checks[checked.local.bundlePath] = nil
            readErrors[checked.local.bundlePath] = reason
        }
        applyRead(read)
        guard case .success(checked.local) = read else { return }
        ignoreCurrent()
    }

    /// 面板/读取任务的编排：闭包返回 nil 表示用户取消，保留既有结论与条目。
    func choose(read: @escaping () -> Result<LocalMASApp, AppStoreUpdateUnavailable>?) {
        stop()
        cancelled = false
        let ticket = generation
        busy = true
        let task = Task { @MainActor in
            defer {
                if self.generation == ticket {
                    self.busy = false
                    self.job = nil
                }
            }
            guard self.generation == ticket else { return }
            guard let result = read() else {
                if self.generation == ticket { self.cancelled = true }
                return
            }
            guard self.generation == ticket else { return }
            self.applyRead(result)
            if case .success(let app) = result { self.picked[app.bundlePath] = app }
        }
        job = task
    }

    /// 仅在「已确认有更高版本」且当前所选 App 一致、非 busy 时写规则；
    /// 选择、失败、取消、重查中或过时结果都不走这里。
    func ignoreCurrent() {
        guard !busy, let current = local,
              case .updateAvailable(let app, let remote, _) = outcome,
              app.bundleID == current.bundleID else { return }
        guard let rule = AppStoreUpdateIgnoreRule(
            bundleID: app.bundleID,
            channel: .macAppStoreCN,
            remoteVersion: remote.version
        ) else { return }
        do {
            try preferences?.add(rule)
            ignoredSet = preferences?.rules ?? ignoredSet
            saveMessage = nil
        } catch {
            // 持久化失败：不落本地规则，明示原因，仍保留原提醒。
            saveMessage = error.localizedDescription
        }
    }

    /// 撤销当前命中的那一条精确规则；不影响其他 Bundle ID 或版本。
    func revokeIgnore() {
        guard !busy, let current = local,
              let rule = matchedRule,
              rule.bundleID == current.bundleID else { return }
        restoreRule(rule)
    }

    /// 列表内逐条恢复：按精确三元组删除对应规则，不限制必须是当前所选 App。
    /// 仅 busy 守卫；删除后不自动联网，重检只能由用户再次显式查询。
    func restoreRule(_ rule: AppStoreUpdateIgnoreRule) {
        guard !busy else { return }
        do {
            try preferences?.remove(rule)
            ignoredSet = preferences?.rules ?? AppStoreUpdateIgnoreSet()
            saveMessage = nil
        } catch {
            // 持久化失败：保持现有规则不变，明示原因。
            saveMessage = error.localizedDescription
        }
    }

    func stop() {
        stopScan()
        if busy { cancelled = true }
        generation = UUID()
        job?.cancel()
        job = nil
        busy = false
    }
}
