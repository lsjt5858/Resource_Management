import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor
@Suite struct AppStoreUpdateIgnorePreferencesTests {
    private static let bundleID = "dev.example.preview.editor"

    private static func makeRule(_ version: String) -> AppStoreUpdateIgnoreRule {
        AppStoreUpdateIgnoreRule(
            bundleID: bundleID,
            channel: .macAppStoreCN,
            remoteVersion: version)!
    }

    private func isolatedDefaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "ResourceManagement.Ignore.\(UUID())"))
    }

    @Test func addAndRemovePersistToIsolatedSuite() throws {
        let defaults = try isolatedDefaults()
        let store = AppStoreUpdateIgnorePreferences(defaults: defaults)
        let rule = Self.makeRule("2.4.0")

        try store.add(rule)
        #expect(store.rules.ignores(
            bundleID: Self.bundleID, remoteVersion: "2.4.0", channel: .macAppStoreCN))

        let reloaded = AppStoreUpdateIgnorePreferences(defaults: defaults)
        #expect(reloaded.rules.ignores(
            bundleID: Self.bundleID, remoteVersion: "2.4.0", channel: .macAppStoreCN))

        try reloaded.remove(rule)
        let afterRemove = AppStoreUpdateIgnorePreferences(defaults: defaults)
        #expect(afterRemove.rules.rules.isEmpty)
    }

    @Test func twoInstancesMergeRulesWithoutLosingEachOther() throws {
        let defaults = try isolatedDefaults()
        let first = AppStoreUpdateIgnorePreferences(defaults: defaults)
        let second = AppStoreUpdateIgnorePreferences(defaults: defaults)

        try first.add(Self.makeRule("2.4.0"))
        // second 写入前重读合并：不会用自己的空缓存丢掉 first 的规则。
        try second.add(Self.makeRule("2.5.0"))
        #expect(second.rules.ignores(bundleID: Self.bundleID, remoteVersion: "2.4.0", channel: .macAppStoreCN))
        #expect(second.rules.ignores(bundleID: Self.bundleID, remoteVersion: "2.5.0", channel: .macAppStoreCN))

        // first 副本刷新后看到 second 写入的规则，自己的规则仍在。
        first.reload()
        #expect(first.rules.ignores(bundleID: Self.bundleID, remoteVersion: "2.4.0", channel: .macAppStoreCN))
        #expect(first.rules.ignores(bundleID: Self.bundleID, remoteVersion: "2.5.0", channel: .macAppStoreCN))

        try second.remove(Self.makeRule("2.5.0"))
        first.reload()
        #expect(first.rules.ignores(bundleID: Self.bundleID, remoteVersion: "2.4.0", channel: .macAppStoreCN))
        #expect(!first.rules.ignores(bundleID: Self.bundleID, remoteVersion: "2.5.0", channel: .macAppStoreCN))
    }

    @Test func corruptPayloadIsKeptAndWritesAreRefused() throws {
        let defaults = try isolatedDefaults()
        let raw = Data("not-json".utf8)
        defaults.set(raw, forKey: AppStoreUpdateIgnorePreferences.key)

        let store = AppStoreUpdateIgnorePreferences(defaults: defaults)
        // 镜像回空，绝不据此忽略；但原字节保留。
        #expect(store.rules.rules.isEmpty)

        let rule = Self.makeRule("2.4.0")
        #expect(throws: AppStoreUpdateIgnorePreferences.SaveError.unavailable) {
            try store.add(rule)
        }
        #expect(throws: AppStoreUpdateIgnorePreferences.SaveError.unavailable) {
            try store.remove(rule)
        }
        // 拒写：损坏原值没有被空集或新规则覆盖。
        #expect(defaults.data(forKey: AppStoreUpdateIgnorePreferences.key) == raw)
    }

    @Test func nonDataPayloadIsKeptAndWritesAreRefused() throws {
        let defaults = try isolatedDefaults()
        defaults.set("not-a-blob", forKey: AppStoreUpdateIgnorePreferences.key)

        let store = AppStoreUpdateIgnorePreferences(defaults: defaults)
        #expect(store.rules.rules.isEmpty)

        let rule = Self.makeRule("2.4.0")
        #expect(throws: AppStoreUpdateIgnorePreferences.SaveError.unavailable) {
            try store.add(rule)
        }
        #expect(throws: AppStoreUpdateIgnorePreferences.SaveError.unavailable) {
            try store.remove(rule)
        }
        // 非 Data 原值保留，没有被规则集合覆盖。
        #expect(defaults.string(forKey: AppStoreUpdateIgnorePreferences.key) == "not-a-blob")
    }

    @Test func removeAbsentRuleIsANoOpWithoutWriting() throws {
        let defaults = try isolatedDefaults()
        let store = AppStoreUpdateIgnorePreferences(defaults: defaults)
        let absent = Self.makeRule("2.4.0")

        // 恢复一条不存在的规则：不抛错、不写键，空集保持空集。
        try store.remove(absent)
        #expect(store.rules.rules.isEmpty)
        #expect(defaults.object(forKey: AppStoreUpdateIgnorePreferences.key) == nil)

        // 先写入另一条规则，再撤销不存在的版本：原有规则不受影响。
        try store.add(Self.makeRule("2.5.0"))
        try store.remove(absent)
        #expect(store.rules.ignores(bundleID: Self.bundleID, remoteVersion: "2.5.0", channel: .macAppStoreCN))
        #expect(!store.rules.ignores(bundleID: Self.bundleID, remoteVersion: "2.4.0", channel: .macAppStoreCN))
    }
}

@MainActor
@Suite struct AppStoreUpdatePageIgnorePreviewTests {
    private static let bundleID = "dev.example.preview.editor"

    @Test func previewIgnoredAnnotatesOnlyResultSample() {
        let plain = AppStoreUpdatePage(preview: true, scenario: .result)
        #expect(plain.ignoredRule == nil)

        let ignored = AppStoreUpdatePage(preview: true, scenario: .result, previewIgnored: true)
        guard let rule = ignored.ignoredRule else {
            Issue.record("已忽略注入下应命中样例规则")
            return
        }
        #expect(rule.bundleID == Self.bundleID)
        #expect(rule.remoteVersion == "2.4.0")
        #expect(rule.channel == .macAppStoreCN)

        // 非更新场景即便注入已忽略也不标注；预览不读写偏好存储。
        #expect(AppStoreUpdatePage(preview: true, scenario: .empty, previewIgnored: true).ignoredRule == nil)
        #expect(AppStoreUpdatePage(preview: true, scenario: .failure, previewIgnored: true).ignoredRule == nil)
        #expect(AppStoreUpdatePage(preview: true, scenario: .initial, previewIgnored: true).ignoredRule == nil)
    }
}

// MARK: - 生产页面状态链离屏验收
//
// 下列用例全部使用隔离 UserDefaults suite 与桩传输。响应均为去敏受控 fixture，
// 不是 Apple 官方真实 Lookup 响应：不发起网络请求、不读取私人偏好、不操作日用系统。
// 真实联网探针仍由 RESOURCE_LIVE_LOOKUP=1 单独 opt-in，不在本套件内。

@MainActor
@Suite struct AppStoreUpdatePageIgnoreFlowTests {
    private static let bundleID = "dev.example.preview.editor"
    private static let otherBundleID = "dev.example.other.editor"

    private static func sampleLocal(version: String = "1.8.2") -> LocalMASApp {
        LocalMASApp(
            bundlePath: "/Applications/预览样例编辑器.app",
            bundleID: bundleID,
            marketingVersion: version,
            masReceiptPresent: true
        )
    }

    /// 受控 fixture（去敏样例），结构对齐中国区 Lookup 公开字段；非官方实时响应。
    private static func fixtureData(
        remoteVersion: String,
        bundleID: String = bundleID,
        kind: String = "mac-software"
    ) -> Data {
        let json = """
        {
          "resultCount": 1,
          "results": [{
            "bundleId": "\(bundleID)",
            "kind": "\(kind)",
            "version": "\(remoteVersion)",
            "trackName": "预览样例编辑器",
            "sellerName": "示例开发者"
          }]
        }
        """
        return Data(json.utf8)
    }

    private func makeDefaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "ResourceManagement.IgnoreFlow.\(UUID())"))
    }

    private func makeModel(
        defaults: UserDefaults,
        local: LocalMASApp,
        data: Data
    ) -> (model: AppStoreUpdateCheckModel, prefs: AppStoreUpdateIgnorePreferences) {
        let prefs = AppStoreUpdateIgnorePreferences(defaults: defaults)
        let transport = StubLookupTransport(result: .success(data))
        let model = AppStoreUpdateCheckModel(transport: transport, preferences: prefs, local: local)
        return (model, prefs)
    }

    private func makePage(model: AppStoreUpdateCheckModel) -> AppStoreUpdatePage {
        AppStoreUpdatePage(preview: false, scenario: .initial, model: model)
    }

    /// 驱动状态机同一个 `refresh()` 查询回调，并等待其后台任务结算；不存在绕过守卫的测试入口。
    private func performRefresh(_ model: AppStoreUpdateCheckModel) async {
        guard let task = model.refresh() else {
            Issue.record("已选 App 时应返回查询任务")
            return
        }
        await task.value
    }

    @Test func selectingAnotherAppRetainsOnlyMatchingVersionEvidence() async throws {
        let first = Self.sampleLocal()
        let (model, _) = makeModel(defaults: try makeDefaults(), local: first,
                                   data: Self.fixtureData(remoteVersion: "2.4.0"))
        await performRefresh(model)
        let checked = model.outcome
        let second = LocalMASApp(bundlePath: "/Applications/Other.app", bundleID: Self.otherBundleID,
                                 marketingVersion: "1.0", masReceiptPresent: false)
        model.applyRead(.success(second))
        #expect(model.outcome == .selectedLocally(second))
        model.applyRead(.success(first))
        #expect(model.outcome == checked)
        let upgraded = Self.sampleLocal(version: "3.0")
        model.applyRead(.success(upgraded))
        #expect(model.outcome == .selectedLocally(upgraded))
    }

    @Test func positiveIgnorePersistsAndRemainsSuppressedOnExplicitRecheck() async throws {
        let defaults = try makeDefaults()
        let local = Self.sampleLocal()
        let (model, prefs) = makeModel(defaults: defaults, local: local, data: Self.fixtureData(remoteVersion: "2.4.0"))
        let page = makePage(model: model)

        await performRefresh(model)
        let first = model.outcome
        guard case .updateAvailable(let app, let remote, _) = first else {
            Issue.record("正例应为有更新，实际：\(first)")
            return
        }
        #expect(app.bundleID == Self.bundleID)
        #expect(remote.version == "2.4.0")
        #expect(model.matchedRule == nil)
        #expect(page.ignoredRule == nil)
        #expect(prefs.rules.rules.isEmpty)

        model.ignoreCurrent()
        #expect(prefs.rules.ignores(
            bundleID: Self.bundleID, remoteVersion: "2.4.0", channel: .macAppStoreCN))
        #expect(model.matchedRule != nil)
        #expect(page.ignoredRule != nil)

        // 规则已落到隔离 suite：新实例重读仍命中，不依赖状态机缓存。
        let reloaded = AppStoreUpdateIgnorePreferences(defaults: defaults)
        #expect(reloaded.rules.ignores(
            bundleID: Self.bundleID, remoteVersion: "2.4.0", channel: .macAppStoreCN))

        // 用户再次显式查询（恢复/忽略都不触发自动重检）：同一精确版本仍被压制。
        await performRefresh(model)
        guard case .updateAvailable = model.outcome else {
            Issue.record("重检应为有更新，实际：\(model.outcome)")
            return
        }
        #expect(model.matchedRule != nil)
    }

    @Test func otherVersionAndBundleAreNotSuppressed() async throws {
        let defaults = try makeDefaults()
        let prefs = AppStoreUpdateIgnorePreferences(defaults: defaults)
        try prefs.add(AppStoreUpdateIgnoreRule(
            bundleID: Self.bundleID, channel: .macAppStoreCN, remoteVersion: "2.4.0")!)

        let local = Self.sampleLocal()

        // 同 Bundle、不同远端版本：旧规则不吞掉新版本提醒。
        let versionTransport = StubLookupTransport(
            result: .success(Self.fixtureData(remoteVersion: "2.5.0")))
        let versionModel = AppStoreUpdateCheckModel(transport: versionTransport, preferences: prefs, local: local)
        await performRefresh(versionModel)
        guard case .updateAvailable(_, let remote, _) = versionModel.outcome else {
            Issue.record("版本对照应为有更新，实际：\(versionModel.outcome)")
            return
        }
        #expect(remote.version == "2.5.0")
        #expect(versionModel.matchedRule == nil)

        // 不同 Bundle ID：响应核对判为条目不一致，不命中任何规则。
        let bundleTransport = StubLookupTransport(result: .success(
            Self.fixtureData(remoteVersion: "2.4.0", bundleID: Self.otherBundleID)))
        let bundleModel = AppStoreUpdateCheckModel(transport: bundleTransport, preferences: prefs, local: local)
        await performRefresh(bundleModel)
        #expect(bundleModel.outcome.unavailableReason == .bundleIDMismatch)
        #expect(bundleModel.matchedRule == nil)
    }

    @Test func malformedResponsesNeverMatchIgnoreRule() async throws {
        let defaults = try makeDefaults()
        let prefs = AppStoreUpdateIgnorePreferences(defaults: defaults)
        let local = Self.sampleLocal()

        let cases: [(label: String, data: Data, expected: AppStoreUpdateUnavailable)] = [
            ("broken json", Data("not json".utf8), .invalidResponse),
            ("non-mac catalog", Self.fixtureData(remoteVersion: "2.4.0", kind: "software"), .nonMacSoftware),
            ("no match", Data(#"{"resultCount":0,"results":[]}"#.utf8), .noMatch)
        ]
        for entry in cases {
            let transport = StubLookupTransport(result: .success(entry.data))
            let model = AppStoreUpdateCheckModel(transport: transport, preferences: prefs, local: local)
            await performRefresh(model)
            #expect(model.outcome.unavailableReason == entry.expected, "\(entry.label)")
            #expect(model.matchedRule == nil, "\(entry.label)")
        }
        // 任何不可用路径都不产生或命中忽略规则。
        #expect(prefs.rules.rules.isEmpty)
    }

    @Test func restoreOtherBundleRuleIsRejectedAndRuleStaysIntact() async throws {
        let defaults = try makeDefaults()
        let prefs = AppStoreUpdateIgnorePreferences(defaults: defaults)
        // 另一个 Bundle 的规则：当前所选 App 无权撤销它。
        try prefs.add(AppStoreUpdateIgnoreRule(
            bundleID: Self.otherBundleID, channel: .macAppStoreCN, remoteVersion: "2.4.0")!)

        let local = Self.sampleLocal()
        let transport = StubLookupTransport(result: .success(Self.fixtureData(remoteVersion: "2.4.0")))
        let model = AppStoreUpdateCheckModel(transport: transport, preferences: prefs, local: local)
        await performRefresh(model)

        // 当前状态机无命中规则，撤销动作空转；另一 Bundle 的规则原样保留。
        model.revokeIgnore()
        #expect(prefs.rules.ignores(
            bundleID: Self.otherBundleID, remoteVersion: "2.4.0", channel: .macAppStoreCN))
        #expect(model.matchedRule == nil)
    }

    @Test func restoreThenExplicitRecheckBringsReminderBack() async throws {
        let defaults = try makeDefaults()
        let local = Self.sampleLocal()
        let (model, prefs) = makeModel(
            defaults: defaults, local: local, data: Self.fixtureData(remoteVersion: "2.4.0"))

        await performRefresh(model)
        model.ignoreCurrent()
        #expect(model.matchedRule != nil)

        // 恢复：只删规则，不自动联网；当前结论标签即时复位。
        model.revokeIgnore()
        #expect(prefs.rules.rules.isEmpty)
        #expect(model.matchedRule == nil)

        // 用户再次显式查询：提醒重新出现，且不被旧规则压制。
        await performRefresh(model)
        guard case .updateAvailable = model.outcome else {
            Issue.record("恢复后重检应为有更新，实际：\(model.outcome)")
            return
        }
        #expect(model.matchedRule == nil)
    }
}

// MARK: - 已隐藏列表离屏挂载验收
//
// 正式页面以无边框窗口离屏挂载：不激活前台、不访问商店、不写个人资料。
// 隔离 UserDefaults suite；桩传输仅返回去敏受控 fixture，非官方实时响应。

@MainActor
@Suite struct AppStoreUpdateHiddenListTests {
    private static let bundleID = "dev.example.preview.editor"
    private static let otherBundleID = "dev.example.other.editor"

    private static func rule(_ bundleID: String, version: String) -> AppStoreUpdateIgnoreRule {
        AppStoreUpdateIgnoreRule(
            bundleID: bundleID, channel: .macAppStoreCN, remoteVersion: version)!
    }

    private static func sampleLocal() -> LocalMASApp {
        LocalMASApp(
            bundlePath: "/Applications/预览样例编辑器.app",
            bundleID: bundleID,
            marketingVersion: "1.8.2",
            masReceiptPresent: true
        )
    }

    private func isolatedDefaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "ResourceManagement.HiddenList.\(UUID())"))
    }

    /// 无边框离屏挂载；返回窗口与宿主视图，断言保持未可见、未激活。
    private func mountOffscreen<V: View>(_ view: V) -> (host: NSWindow, root: NSHostingView<V>) {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        let host = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1000, height: 676),
            styleMask: [.borderless], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: view)
        root.frame = CGRect(x: 0, y: 0, width: 1000, height: 676)
        host.contentView = root
        root.layoutSubtreeIfNeeded()
        return (host, root)
    }

    @Test func listRendersPersistedRulesAndStaysCollapsed() throws {
        let defaults = try isolatedDefaults()
        let prefs = AppStoreUpdateIgnorePreferences(defaults: defaults)
        let ruleA = Self.rule(Self.bundleID, version: "2.4.0")
        let ruleB = Self.rule(Self.otherBundleID, version: "3.1.2")
        try prefs.add(ruleA)
        try prefs.add(ruleB)

        let model = AppStoreUpdateCheckModel(preferences: prefs, local: Self.sampleLocal())
        let page = AppStoreUpdatePage(preview: false, scenario: .initial, model: model)
        let (host, _) = mountOffscreen(page)
        defer { host.contentView = nil }

        #expect(appActivationProhibited())
        #expect(!host.isVisible && !NSApp.isActive)

        let listed = page.hiddenRules
        #expect(listed.count == 2)
        #expect(listed.contains(ruleA))
        #expect(listed.contains(ruleB))
        #expect(listed.allSatisfy { $0.channel == .macAppStoreCN })
        // 默认折叠：不展开行内细节。
        #expect(page.isHiddenListExpanded == false)

        // 规则持久化在隔离 suite，不依赖页面缓存。
        let reloaded = AppStoreUpdateIgnorePreferences(defaults: defaults)
        #expect(reloaded.rules.ignores(bundleID: Self.bundleID, remoteVersion: "2.4.0", channel: .macAppStoreCN))
        #expect(reloaded.rules.ignores(bundleID: Self.otherBundleID, remoteVersion: "3.1.2", channel: .macAppStoreCN))
    }

    @Test func rowRestoreRemovesExactRuleKeepsOthersWithoutAutoRefresh() throws {
        let defaults = try isolatedDefaults()
        let prefs = AppStoreUpdateIgnorePreferences(defaults: defaults)
        let ruleA = Self.rule(Self.bundleID, version: "2.4.0")
        let ruleB = Self.rule(Self.otherBundleID, version: "3.1.2")
        try prefs.add(ruleA)
        try prefs.add(ruleB)

        let model = AppStoreUpdateCheckModel(preferences: prefs, local: Self.sampleLocal())
        let page = AppStoreUpdatePage(preview: false, scenario: .initial, model: model)
        let (host, _) = mountOffscreen(page)
        defer { host.contentView = nil }

        // 列表「恢复」按钮回调的就是 model.restoreRule(rule)；不经过第二条路径。
        model.restoreRule(ruleA)

        let listed = page.hiddenRules
        #expect(listed == [ruleB])
        #expect(!prefs.rules.ignores(bundleID: Self.bundleID, remoteVersion: "2.4.0", channel: .macAppStoreCN))
        #expect(prefs.rules.ignores(bundleID: Self.otherBundleID, remoteVersion: "3.1.2", channel: .macAppStoreCN))

        // 恢复不自动联网：结论仍停留在已选本地 App，忙碌态清空，未触发查询。
        guard case .selectedLocally = model.outcome else {
            Issue.record("恢复后不应自动重检，实际：\(model.outcome)")
            return
        }
        #expect(!model.busy)

        let reloaded = AppStoreUpdateIgnorePreferences(defaults: defaults)
        #expect(!reloaded.rules.ignores(bundleID: Self.bundleID, remoteVersion: "2.4.0", channel: .macAppStoreCN))
        #expect(reloaded.rules.ignores(bundleID: Self.otherBundleID, remoteVersion: "3.1.2", channel: .macAppStoreCN))
    }

    @Test func restoreAbsentRuleIsNoOp() throws {
        let defaults = try isolatedDefaults()
        let prefs = AppStoreUpdateIgnorePreferences(defaults: defaults)
        let present = Self.rule(Self.bundleID, version: "2.4.0")
        try prefs.add(present)

        let model = AppStoreUpdateCheckModel(preferences: prefs, local: Self.sampleLocal())
        let absent = Self.rule(Self.bundleID, version: "2.4.9")
        model.restoreRule(absent)

        #expect(pageRules(model) == [present])
        #expect(prefs.rules.ignores(bundleID: Self.bundleID, remoteVersion: "2.4.0", channel: .macAppStoreCN))
        #expect(model.saveMessage == nil)
    }

    @Test func corruptPayloadRefusesRowRestoreAndKeepsBytes() throws {
        let defaults = try isolatedDefaults()
        let raw = Data("not-json".utf8)
        defaults.set(raw, forKey: AppStoreUpdateIgnorePreferences.key)

        let prefs = AppStoreUpdateIgnorePreferences(defaults: defaults)
        #expect(prefs.rules.rules.isEmpty)
        let model = AppStoreUpdateCheckModel(preferences: prefs, local: Self.sampleLocal())
        let page = AppStoreUpdatePage(preview: false, scenario: .initial, model: model)
        let (host, _) = mountOffscreen(page)
        defer { host.contentView = nil }

        // 损坏载荷下逐条恢复被拒写：保留原字节，提示原因，镜像仍为空。
        model.restoreRule(Self.rule(Self.bundleID, version: "2.4.0"))
        #expect(page.currentSaveMessage != nil)
        #expect(model.ignoredSet.rules.isEmpty)
        #expect(defaults.data(forKey: AppStoreUpdateIgnorePreferences.key) == raw)
    }

    @Test func previewMountsWithoutListAndWritesNoPreferences() {
        let page = AppStoreUpdatePage(preview: true, scenario: .result, previewIgnored: true)
        let (host, _) = mountOffscreen(page)
        defer { host.contentView = nil }

        // 预览不渲染隐藏列表，也不读写偏好存储。
        #expect(page.hiddenRules.isEmpty)
        #expect(page.ignoredRule != nil)
    }

    private func pageRules(_ model: AppStoreUpdateCheckModel) -> [AppStoreUpdateIgnoreRule] {
        model.allRules
    }

    private func appActivationProhibited() -> Bool {
        NSApplication.shared.activationPolicy() == .prohibited && !NSApp.isActive
    }
}

private final class StubLookupTransport: AppStoreLookupTransport, Sendable {
    private let result: Result<Data, AppStoreLookupError>
    init(result: Result<Data, AppStoreLookupError>) { self.result = result }

    func lookup(bundleID: String, country: String) async throws -> Data {
        switch result {
        case .success(let data): return data
        case .failure(let error): throw error
        }
    }
}

private extension AppStoreUpdateOutcome {
    var unavailableReason: AppStoreUpdateUnavailable? {
        guard case .unavailable(let reason) = self else { return nil }
        return reason
    }
}
