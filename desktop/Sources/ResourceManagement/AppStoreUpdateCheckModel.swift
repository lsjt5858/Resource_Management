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
/// - 忽略规则读写专用偏好封装；本状态机不发起自动查询、通知、下载或升级。
@MainActor
internal final class AppStoreUpdateCheckModel: ObservableObject {
    @Published private(set) var local: LocalMASApp?
    @Published private(set) var outcome: AppStoreUpdateOutcome = .notSelected
    @Published private(set) var busy = false
    @Published private(set) var cancelled = false
    @Published private(set) var ignoredSet = AppStoreUpdateIgnoreSet()
    @Published var saveMessage: String?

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
        }
        if let preferences {
            ignoredSet = preferences.rules
        }
    }

    /// 页面挂载时惰性接入专用偏好封装：已持有注入实例（隔离 suite）时直接返回，
    /// 不构造默认实例、不读默认偏好；仅生产路径在此才构造默认实例。
    func ensurePreferences() {
        guard preferences == nil else { return }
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

    /// 显式「查询」按钮的唯一查询入口；不存在第二条并行查询路径。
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
        let task = Task { @MainActor in
            let result = await AppStoreUpdateChecker.check(
                local: local,
                transport: self.transport ?? AppStoreLookupHTTPClient())
            guard self.generation == ticket else { return }
            self.busy = false
            self.job = nil
            self.outcome = result
        }
        job = task
        return task
    }

    /// 面板选定成功后的回写；读取失败清掉旧条目，禁止再拿上一个 App 发起查询。
    func applyRead(_ result: Result<LocalMASApp, AppStoreUpdateUnavailable>) {
        switch result {
        case .success(let app):
            local = app
            outcome = .selectedLocally(app)
        case .failure(let reason):
            local = nil
            outcome = .unavailable(reason)
        }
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
        if busy { cancelled = true }
        generation = UUID()
        job?.cancel()
        job = nil
        busy = false
    }
}
