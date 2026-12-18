import Foundation
import Testing
@testable import ResourceCore

// F005 · 缓存删除去向偏好。只用隔离的 UserDefaults，不写标准偏好，也不执行删除。

@Test func cacheRemovalPreferenceDefaultsAndUnknownValuesFallBackToTrash() {
    #expect(CacheRemovalDestination.allCases == [.trash, .permanent])
    #expect(CacheRemovalDestination.trash.title == "移到废纸篓")
    #expect(CacheRemovalDestination.permanent.title == "永久删除")
    #expect(CacheRemovalPreference.defaultDestination == .trash)
    #expect(CacheRemovalPreference.destination(from: nil) == .trash)
    #expect(CacheRemovalPreference.destination(from: "") == .trash)
    #expect(CacheRemovalPreference.destination(from: "delete") == .trash)
    #expect(CacheRemovalPreference.destination(from: "permanent") == .permanent)
    #expect(CacheRemovalPreference.destination(from: "trash") == .trash)
    #expect(CacheRemovalPreference.scopeNote.contains("仅影响清理页缓存"))
    #expect(CacheRemovalPreference.scopeNote.contains("卸载内容仍移到废纸篓"))
    #expect(CacheRemovalPreference.scopeNote.contains("不能推断其他模块"))
}

@Test func cacheRemovalPreferencePersistsInIsolatedDefaults() throws {
    let suite = "ResourceManagement.F005.Preferences.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    #expect(CacheRemovalPreference.current(in: defaults) == .trash)
    CacheRemovalPreference.set(.permanent, in: defaults)
    #expect(CacheRemovalPreference.current(in: defaults) == .permanent)
    #expect(defaults.string(forKey: CacheRemovalPreference.preferenceKey) == "permanent")
    CacheRemovalPreference.set(.trash, in: defaults)
    #expect(CacheRemovalPreference.current(in: defaults) == .trash)

    // 未知持久化值回退默认，不报错也不删除键。
    defaults.set("unexpected", forKey: CacheRemovalPreference.preferenceKey)
    #expect(CacheRemovalPreference.current(in: defaults) == .trash)
}
