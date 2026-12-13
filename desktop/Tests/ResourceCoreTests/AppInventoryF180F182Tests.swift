import Foundation
#if !MOLE_MEMORY_CHECK
import Testing
#endif
@testable import ResourceCore

// F180 · 应用清单解码容错：必需锚点 name/path（缺失 / null / 类型错误 / 空串 /
// 非法 path）整行计入 droppedRows；可选元数据区分 `.value` / `.unknown` /
// `.invalid`，错类型的保留行标记 `partial`。F182 · 身份键 = 清单直出绝对路径，
// 元数据刷新 / 消失重现 / 筛选排序后行身份稳定。全部用合成 JSON 与保留目录下的
// 只读夹具，不调用 CLI、不读取宿主目录。

#if !MOLE_MEMORY_CHECK
@Suite struct AppInventoryF180F182Tests {

    @Test func wellFormedRowKeepsValidFields() throws {
        let dir = try Self.tempFixtureDir()
        try checkWellFormedRow(in: dir)
    }

    @Test func optionalUnknownVsInvalidPartial() throws {
        let dir = try Self.tempFixtureDir()
        try checkOptionalStates(in: dir)
    }

    @Test func invalidAnchorRowsAreDropped() throws {
        let dir = try Self.tempFixtureDir()
        try checkInvalidAnchors(in: dir)
    }

    @Test func structurallyBadRowsAreSkippedCounted() throws {
        let dir = try Self.tempFixtureDir()
        try checkStructurallyBadRows(in: dir)
    }

    @Test func emptyArrayDistinguishedFromAllDropped() throws {
        let dir = try Self.tempFixtureDir()
        try checkEmptyVsAllDropped(in: dir)
    }

    @Test func nonArrayPayloadFailsAsInvalidJSON() throws {
        try checkNonArrayPayloadRejected()
    }

    @Test func pathIdentityStableAcrossMetadataChurnAndSelection() throws {
        let dir = try Self.tempFixtureDir()
        try checkPathIdentityAndSelection(in: dir)
    }

    @Test func fixtureHoldsTwoSameNameAppsAndSymlinkAlias() throws {
        let dir = try Self.tempFixtureDir()
        try checkFilesystemFixture(in: dir)
    }

    private static func tempFixtureDir() throws -> URL {
        let parent = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let dir = parent.appendingPathComponent("mole-appinventory-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
#endif

private func decodeInventory(_ json: String) throws -> AppInventory {
    try JSONDecoder().decode(AppInventory.self, from: Data(json.utf8))
}

private func checkWellFormedRow(in working: URL) throws {
    _ = working
    let inventory = try decodeInventory(#"""
    [
      {"name": "Alpha", "bundle_id": "com.alpha", "source": "App",
       "uninstall_name": "alpha", "path": "/Applications/Alpha.app", "size": "96 MB"}
    ]
    """#)
    guard inventory.droppedRows == 0, inventory.partialRows == 0,
          let app = inventory.apps.first,
          app.name == "Alpha", app.path == "/Applications/Alpha.app",
          app.bundle_id == .value("com.alpha"), app.source == .value("App"),
          app.uninstall_name == .value("alpha"), app.size == .value("96 MB"),
          app.partial == false else { throw Failure.badFixture }
}

private func checkOptionalStates(in working: URL) throws {
    _ = working
    let inventory = try decodeInventory(#"""
    [
      {"name": "缺可选", "bundle_id": null, "source": "App", "path": "/Applications/A.app"},
      {"name": "空可选", "bundle_id": "", "source": "", "uninstall_name": "", "path": "/Applications/B.app", "size": ""},
      {"name": "错类型", "bundle_id": 42, "source": ["App"], "uninstall_name": null, "path": "/Applications/C.app", "size": "12 KB"}
    ]
    """#)
    guard inventory.droppedRows == 0, inventory.apps.count == 3 else { throw Failure.badFixture }
    let first = inventory.apps[0]
    guard first.bundle_id == .unknown, first.size == .unknown, first.uninstall_name == .unknown,
          first.partial == false else { throw Failure.badFixture }
    let second = inventory.apps[1]
    guard second.bundle_id == .unknown, second.source == .unknown,
          second.uninstall_name == .unknown, second.size == .unknown,
          second.partial == false else { throw Failure.badFixture }
    let third = inventory.apps[2]
    guard third.bundle_id == .invalid, third.source == .invalid,
          third.size == .value("12 KB"), third.partial == true,
          inventory.partialRows == 1 else { throw Failure.badFixture }
}

private func checkInvalidAnchors(in working: URL) throws {
    _ = working
    let inventory = try decodeInventory(#"""
    [
      {"name": "有路径", "bundle_id": "com.ok", "source": "App", "path": "/Applications/Ok.app", "size": "12 KB"},
      {"name": "缺路径", "bundle_id": "com.nopath", "source": "App", "size": "12 KB"},
      {"bundle_id": "com.noname", "source": "App", "path": "/Applications/NoName.app", "size": "12 KB"},
      {"name": null, "bundle_id": "com.nullname", "source": "App", "path": "/Applications/Null.app"},
      {"name": "空路径", "bundle_id": "com.emptypath", "path": "", "size": "12 KB"},
      {"name": "相对路径", "bundle_id": "com.relative", "path": "Relative.app", "size": "12 KB"},
      {"name": "数字路径", "bundle_id": "com.numeric", "path": 7, "size": "12 KB"}
    ]
    """#)
    guard inventory.apps.count == 1, inventory.droppedRows == 6,
          inventory.apps.first?.bundle_id == .value("com.ok") else { throw Failure.badFixture }
}

private func checkStructurallyBadRows(in working: URL) throws {
    _ = working
    let inventory = try decodeInventory(#"""
    [
      {"name": "好行", "bundle_id": "com.ok", "source": "App", "uninstall_name": "ok",
       "path": "/Applications/Ok.app", "size": "12 KB"},
      123,
      "not-an-object",
      null,
      {"name": "坏容量保留", "bundle_id": "com.bad", "source": "App", "uninstall_name": "bad",
       "path": "/Applications/Bad.app", "size": "1MB+ unknown"},
      [1, 2]
    ]
    """#)
    guard inventory.apps.count == 2, inventory.droppedRows == 4,
          let bad = inventory.apps.first(where: { $0.bundle_id == .value("com.bad") }),
          bad.size == .value("1MB+ unknown"),
          AppOrdering.estimatedBytes(bad.size.text ?? "") == nil
    else { throw Failure.badFixture }
}

private func checkEmptyVsAllDropped(in working: URL) throws {
    _ = working
    let empty = try decodeInventory("[]")
    guard empty.apps.isEmpty, empty.droppedRows == 0, empty.partialRows == 0 else { throw Failure.badFixture }
    let allBad = try decodeInventory("[42, \"x\", null]")
    guard allBad.apps.isEmpty, allBad.droppedRows == 3 else { throw Failure.badFixture }
}

private func checkNonArrayPayloadRejected() throws {
    do {
        _ = try ReadOnlyCLI.decodePayload(AppInventory.self, from: Data(#"{"name": "object"}"#.utf8))
        throw Failure.badFixture
    } catch CLIError.invalidJSON {}
    do {
        _ = try ReadOnlyCLI.decodePayload(AppInventory.self, from: Data("not-json".utf8))
        throw Failure.badFixture
    } catch CLIError.invalidJSON {}
}

private func checkPathIdentityAndSelection(in working: URL) throws {
    _ = working
    // 快照 1：两份同名 Editor，路径不同；选中第一份。
    let first = "/fixture/First/Editor.app"
    let second = "/fixture/Second/Editor.app"
    let snapshot1 = try decodeInventory(#"""
    [
      {"name": "Editor", "bundle_id": "test.a", "source": "App", "uninstall_name": "editor",
       "path": "\#(first)", "size": "1 KB"},
      {"name": "Editor", "bundle_id": "test.b", "source": "Homebrew", "uninstall_name": "editor-b",
       "path": "\#(second)", "size": "2 KB"}
    ]
    """#)
    guard snapshot1.apps.map(\.id) == [first, second],
          Set(snapshot1.apps.map(\.id)).count == 2 else { throw Failure.identity }
    let selection: Set<String> = [snapshot1.apps[0].id]

    // 快照 2：同路径元数据刷新（名称 / 来源 / 卸载名 / 容量都变），身份不变。
    let snapshot2 = try decodeInventory(#"""
    [
      {"name": "Editor Pro", "bundle_id": "test.a2", "source": "Homebrew", "uninstall_name": "editor-renamed",
       "path": "\#(first)", "size": "3 KB"},
      {"name": "Editor", "bundle_id": "test.b", "source": "App", "uninstall_name": "editor-b",
       "path": "\#(second)", "size": "2 KB"}
    ]
    """#)
    guard let refreshed = snapshot2.apps.first(where: { $0.path == first }),
          refreshed.id == first, selection.contains(refreshed.id) else { throw Failure.identity }

    // 快照 3：第一份消失，选中项暂不匹配任何行；快照 4：同路径重现，重新匹配。
    let snapshot3 = try decodeInventory(#"""
    [
      {"name": "Editor", "bundle_id": "test.b", "source": "App", "uninstall_name": "editor-b",
       "path": "\#(second)", "size": "2 KB"}
    ]
    """#)
    guard !snapshot3.apps.contains(where: { selection.contains($0.id) }) else { throw Failure.identity }
    let snapshot4 = try decodeInventory(#"""
    [
      {"name": "Editor", "bundle_id": "test.a", "source": "App", "uninstall_name": "editor",
       "path": "\#(first)", "size": "1 KB"}
    ]
    """#)
    guard let restored = snapshot4.apps.first, restored.id == first,
          selection.contains(restored.id) else { throw Failure.identity }

    // 筛选 + 双向排序后，同一行的身份键仍指向原路径。
    let filtered = AppInventoryFilter.apply(snapshot1.apps, query: "Editor", source: "全部来源",
                                            size: .all, ordering: .size, descending: false)
    guard filtered.map(\.id) == [first, second] else { throw Failure.identity }
    let reversed = AppInventoryFilter.apply(snapshot1.apps, query: "Editor", source: "全部来源",
                                            size: .all, ordering: .size, descending: true)
    guard reversed.map(\.id) == [second, first], selection.contains(first) else { throw Failure.identity }
}

private func checkFilesystemFixture(in working: URL) throws {
    let fm = FileManager.default
    let firstApp = working.appendingPathComponent("First/Editor.app", isDirectory: true)
    let secondApp = working.appendingPathComponent("Second/Editor.app", isDirectory: true)
    let alias = working.appendingPathComponent("First/Editor Alias.app", isDirectory: true)
    for dir in [firstApp, secondApp] {
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    try fm.createSymbolicLink(atPath: alias.path, withDestinationPath: "../Second/Editor.app")

    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: firstApp.path, isDirectory: &isDir), isDir.boolValue,
          fm.fileExists(atPath: secondApp.path, isDirectory: &isDir), isDir.boolValue,
          fm.fileExists(atPath: alias.path, isDirectory: &isDir), isDir.boolValue,
          firstApp.path != secondApp.path else { throw Failure.fixture }
    let resolvedAlias = alias.resolvingSymlinksInPath().standardizedFileURL
    let resolvedSecond = secondApp.resolvingSymlinksInPath().standardizedFileURL
    guard resolvedAlias == resolvedSecond else { throw Failure.fixture }

    // 客户端只对 CLI 实际交付的行负责：同 bundle_id 重复行、符号链接别名行是否去重
    // 由 CLI 扫描层决定，客户端不做二次去重，也不从两条手写 JSON 推断别名已被剔除。
    // 这里的两行仅代表“CLI 交付了这两行”，身份键逐行取交付的 path。
    let delivered = try decodeInventory(#"""
    [
      {"name": "Editor", "bundle_id": "test.a", "source": "App", "path": "\#(firstApp.path)", "size": "1 KB"},
      {"name": "Editor", "bundle_id": "test.b", "source": "App", "path": "\#(secondApp.path)", "size": "2 KB"}
    ]
    """#)
    guard Set(delivered.apps.map(\.id)) == Set([firstApp.path, secondApp.path]) else { throw Failure.identity }
}

/// 统一回归入口：scripts/verify-desktop-readonly.py 的 runner 传入保留目录。
func checkAppInventoryF180F182(in working: URL) throws {
    try checkWellFormedRow(in: working)
    try checkOptionalStates(in: working)
    try checkInvalidAnchors(in: working)
    try checkStructurallyBadRows(in: working)
    try checkEmptyVsAllDropped(in: working)
    try checkNonArrayPayloadRejected()
    try checkPathIdentityAndSelection(in: working)
    try checkFilesystemFixture(in: working)
}

private enum Failure: Error {
    case badFixture, identity, fixture
}
