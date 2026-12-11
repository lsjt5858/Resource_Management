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
