import Foundation
import Testing
@testable import ResourceCore

@Suite struct AppStoreUpdateIgnoreTests {
    private static let bundleID = "dev.example.preview.editor"

    private static func makeLocal(version: String) -> LocalMASApp {
        LocalMASApp(
            bundlePath: "/Applications/预览样例编辑器.app",
            bundleID: bundleID,
            marketingVersion: version,
            masReceiptPresent: true
        )
    }

    private static func makeRemote(version: String) -> AppStoreRemoteEntry {
        AppStoreRemoteEntry(
            bundleID: bundleID,
            version: version,
            name: "预览样例编辑器",
            seller: "示例开发者",
            minimumOSVersion: nil
        )
    }

    private static func updateAvailable(localVersion: String, remoteVersion: String) -> AppStoreUpdateOutcome {
        .updateAvailable(
            local: makeLocal(version: localVersion),
            remote: makeRemote(version: remoteVersion),
            requirement: .unknown)
    }

    private static func rule(version: String) -> AppStoreUpdateIgnoreRule {
        AppStoreUpdateIgnoreRule(
            bundleID: bundleID,
            channel: .macAppStoreCN,
            remoteVersion: version
        )!
    }

    // MARK: - 精确匹配

    @Test func exactBundleChannelVersionMatchesAndOtherVersionsAreNotSwallowed() {
        let set = AppStoreUpdateIgnoreSet(rules: [Self.rule(version: "2.4.0")])
        let channel = AppStoreIgnoreChannel.macAppStoreCN

        #expect(set.ignores(bundleID: Self.bundleID, remoteVersion: "2.4.0", channel: channel))
        // 不同远端版本不命中：旧规则不能吞掉更高（或其他）版本的提醒。
        #expect(!set.ignores(bundleID: Self.bundleID, remoteVersion: "2.5.0", channel: channel))
        #expect(!set.ignores(bundleID: Self.bundleID, remoteVersion: "2.4.1", channel: channel))
        // 不同 Bundle ID 不命中。
        #expect(!set.ignores(bundleID: "dev.example.other", remoteVersion: "2.4.0", channel: channel))

        #expect(set.matchedRule(for: Self.updateAvailable(localVersion: "1.8.2", remoteVersion: "2.4.0")) != nil)
        #expect(set.matchedRule(for: Self.updateAvailable(localVersion: "1.8.2", remoteVersion: "2.5.0")) == nil)
    }

    @Test func addDeduplicatesAndRemoveRevokesExactly() {
        var set = AppStoreUpdateIgnoreSet()
        set.add(Self.rule(version: "2.4.0"))
        set.add(Self.rule(version: "2.4.0"))
        #expect(set.rules.count == 1)

        set.add(Self.rule(version: "2.5.0"))
        #expect(set.rules.count == 2)

        set.remove(Self.rule(version: "2.4.0"))
        #expect(set.rules.map(\.remoteVersion) == ["2.5.0"])
        set.remove(Self.rule(version: "2.5.0"))
        #expect(set.rules.isEmpty)
    }

    @Test func ruleRejectsEmptyIdentityFields() {
        #expect(AppStoreUpdateIgnoreRule(bundleID: "  ", channel: .macAppStoreCN, remoteVersion: "2.4.0") == nil)
        #expect(AppStoreUpdateIgnoreRule(bundleID: Self.bundleID, channel: .macAppStoreCN, remoteVersion: "") == nil)
        #expect(AppStoreUpdateIgnoreRule(bundleID: "", channel: .macAppStoreCN, remoteVersion: "2.4.0") == nil)
    }

    // MARK: - 只对已确认有更新的结论生效

    @Test func matchedRuleOnlyAppliesToUpdateAvailableOutcome() {
        let set = AppStoreUpdateIgnoreSet(rules: [Self.rule(version: "2.4.0")])

        #expect(set.matchedRule(for: Self.updateAvailable(localVersion: "1.8.2", remoteVersion: "2.4.0")) != nil)

        let upToDate = AppStoreUpdateOutcome.upToDate(
            local: Self.makeLocal(version: "2.4.0"),
            remote: Self.makeRemote(version: "2.4.0"),
            requirement: .unknown)
        #expect(set.matchedRule(for: upToDate) == nil)

        let unavailable = AppStoreUpdateOutcome.unavailable(.noMatch)
        #expect(set.matchedRule(for: unavailable) == nil)

        let selected = AppStoreUpdateOutcome.selectedLocally(Self.makeLocal(version: "1.8.2"))
        #expect(set.matchedRule(for: selected) == nil)

        #expect(set.matchedRule(for: .notSelected) == nil)
    }

    // MARK: - 编解码

    @Test func codableRoundtripPreservesRules() throws {
        let original = AppStoreUpdateIgnoreSet(rules: [Self.rule(version: "2.4.0"), Self.rule(version: "2.5.0")])
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(AppStoreUpdateIgnoreSet.self, from: data)
        #expect(decoded == original)
    }

    @Test func ruleDecodesFixedChineseMASChannelAndRejectsOtherChannel() throws {
        let known = #"{"bundleID":"dev.example.preview.editor","channel":"macAppStoreCN","remoteVersion":"2.4.0"}"#.utf8
        let rule = try JSONDecoder().decode(AppStoreUpdateIgnoreRule.self, from: Data(known))
        #expect(rule.channel == .macAppStoreCN)

        // 本功能唯一渠道是中国区 Mac App Store；其他渠道原始值拒绝解码，不静默落地。
        let unknownChannel = #"{"bundleID":"dev.example.preview.editor","channel":"msStore","remoteVersion":"2.4.0"}"#.utf8
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(AppStoreUpdateIgnoreRule.self, from: Data(unknownChannel))
        }
    }

    @Test func decodingRejectsUnknownFieldAndUnsupportedSchema() {
        let unknownField = #"{"schemaVersion":1,"rules":[],"futureRule":true}"#.utf8
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(AppStoreUpdateIgnoreSet.self, from: Data(unknownField))
        }

        let badSchema = #"{"schemaVersion":99,"rules":[]}"#.utf8
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(AppStoreUpdateIgnoreSet.self, from: Data(badSchema))
        }
    }
}
