import Foundation
import Testing
@testable import ResourceCore

// F019 · 已装软件排序 / 筛选增量。全部用解码后的 fixtures，不读取宿主目录、
// 不调用 CLI，也不依赖隐私索引。

private struct FixtureRow {
    let name: String
    let bundle: String
    let source: String
    let uninstall: String
    let path: String
    let size: String
}

private func decode(_ rows: [FixtureRow]) throws -> [InstalledApp] {
    let json = rows.map { row in
        [
            "name": row.name,
            "bundle_id": row.bundle,
            "source": row.source,
            "uninstall_name": row.uninstall,
            "path": row.path,
            "size": row.size
        ]
    }
    return try JSONDecoder().decode([InstalledApp].self, from: JSONSerialization.data(withJSONObject: json))
}

private func fixture() throws -> [InstalledApp] {
    try decode([
        FixtureRow(name: "Alpha", bundle: "com.alpha", source: "App", uninstall: "alpha",
                   path: "/Applications/Alpha.app", size: "1.23GB"),
        FixtureRow(name: "Alpha", bundle: "com.alpha.copy", source: "App", uninstall: "alpha-copy",
                   path: "/Applications/Alpha Copy.app", size: "96 MB"),
        FixtureRow(name: "Beta", bundle: "com.beta", source: "Homebrew", uninstall: "beta",
                   path: "/opt/homebrew/Caskroom/beta", size: "45KB"),
        FixtureRow(name: "Gamma", bundle: "com.gamma", source: "App", uninstall: "gamma",
                   path: "/Applications/Gamma.app", size: "N/A"),
        FixtureRow(name: "Delta", bundle: "com.delta", source: "Homebrew", uninstall: "delta",
                   path: "/Applications/Delta.app", size: "N/A (Steam-managed)"),
        FixtureRow(name: "Epsilon", bundle: "com.epsilon", source: "App", uninstall: "epsilon",
                   path: "/Applications/Epsilon.app", size: "--")
    ])
}

@Test func sourceOptionsDeduplicateAndSortWithAllFirst() throws {
    let apps = try fixture()
    #expect(AppInventoryFilter.sourceOptions(in: apps) == ["全部来源", "App", "Homebrew"])
}

@Test func queryMatchesNameBundleIdAndUninstallNameButNotPath() throws {
    let apps = try fixture()
    let byName = AppInventoryFilter.apply(apps, query: "alpha", source: "全部来源", size: .all, ordering: .name, descending: false)
    #expect(byName.map(\.name) == ["Alpha", "Alpha"])

    let byBundle = AppInventoryFilter.apply(apps, query: "com.beta", source: "全部来源", size: .all, ordering: .name, descending: false)
    #expect(byBundle.compactMap(\.uninstall_name.text) == ["beta"])

    let byUninstall = AppInventoryFilter.apply(apps, query: "delta", source: "全部来源", size: .all, ordering: .name, descending: false)
    #expect(byUninstall.map(\.name) == ["Delta"])

    let caseInsensitive = AppInventoryFilter.apply(apps, query: "GAMMA", source: "全部来源", size: .all, ordering: .name, descending: false)
    #expect(caseInsensitive.map(\.name) == ["Gamma"])

    // 路径不是搜索字段：按路径片段检索不应命中。
    let byPath = AppInventoryFilter.apply(apps, query: "/Applications/Alpha", source: "全部来源", size: .all, ordering: .name, descending: false)
    #expect(byPath.isEmpty)
}

@Test func sizeFilterSplitsKnownAndUnknownWithoutTreatingUnknownAsZero() throws {
    let apps = try fixture()

    let known = AppInventoryFilter.apply(apps, query: "", source: "全部来源", size: .known, ordering: .name, descending: false)
    #expect(known.map(\.name) == ["Alpha", "Alpha", "Beta"])
    #expect(known.allSatisfy { AppOrdering.estimatedBytes($0.size.text ?? "") != nil })

    let unknown = AppInventoryFilter.apply(apps, query: "", source: "全部来源", size: .unknown, ordering: .name, descending: false)
    #expect(unknown.map(\.name) == ["Delta", "Epsilon", "Gamma"])
    #expect(unknown.allSatisfy { AppOrdering.estimatedBytes($0.size.text ?? "") == nil })

    let all = AppInventoryFilter.apply(apps, query: "", source: "全部来源", size: .all, ordering: .name, descending: false)
    #expect(all.count == 6)
}

@Test func sourceQueryAndSizeFiltersCombineWithIntersection() throws {
    let apps = try fixture()

    // Homebrew 且容量已知：只有 Beta。
    let brewKnown = AppInventoryFilter.apply(apps, query: "", source: "Homebrew", size: .known, ordering: .name, descending: false)
    #expect(brewKnown.map(\.name) == ["Beta"])

    // App 且容量未知：Gamma、Epsilon（Delta 属 Homebrew，被来源排除）。
    let appUnknown = AppInventoryFilter.apply(apps, query: "", source: "App", size: .unknown, ordering: .name, descending: false)
    #expect(appUnknown.map(\.name) == ["Epsilon", "Gamma"])

    // 搜索与来源取交集：alpha 不在 Homebrew 来源内。
    let queryAndSource = AppInventoryFilter.apply(apps, query: "alpha", source: "Homebrew", size: .all, ordering: .name, descending: false)
    #expect(queryAndSource.isEmpty)
}

@Test func sizeSortKeepsUnknownLastInBothDirections() throws {
    let apps = try fixture()

    let ascending = AppOrdering.size.arrange(apps, descending: false)
    #expect(ascending.map(\.name) == ["Beta", "Alpha", "Alpha", "Delta", "Epsilon", "Gamma"])

    let descending = AppOrdering.size.arrange(apps, descending: true)
    #expect(descending.map(\.name) == ["Alpha", "Alpha", "Beta", "Delta", "Epsilon", "Gamma"])

    // 未知容量之间不按 0 参与已知容量排序，仅以名称、路径兜底。
    let unknownRows = apps.filter { AppOrdering.estimatedBytes($0.size.text ?? "") == nil }
    #expect(AppOrdering.size.arrange(unknownRows, descending: true).map(\.name) == ["Delta", "Epsilon", "Gamma"])
}

@Test func sourceOrderingGroupsByVerifiableSourceThenName() throws {
    let apps = try fixture()

    let ascending = AppOrdering.source.arrange(apps, descending: false)
    #expect(ascending.map(\.name) == ["Alpha", "Alpha", "Epsilon", "Gamma", "Beta", "Delta"])

    let descending = AppOrdering.source.arrange(apps, descending: true)
    #expect(descending.map(\.name) == ["Beta", "Delta", "Alpha", "Alpha", "Epsilon", "Gamma"])
}

@Test func nameSortBreaksTiesByPathStably() throws {
    let apps = try fixture()
    let ascending = AppOrdering.name.arrange(apps, descending: false)
    let alphaRows = ascending.filter { $0.name == "Alpha" }
    // 路径按字典序兜底：空格(0x20) 排在点号(0x2E) 之前。
    #expect(alphaRows.map(\.path) == ["/Applications/Alpha Copy.app", "/Applications/Alpha.app"])
}

@Test func estimatedBytesParsesCliDisplayFormsAndRejectsUnknown() {
    #expect(AppOrdering.estimatedBytes("1.23GB") == 1_230_000_000)
    #expect(AppOrdering.estimatedBytes("45KB") == 45_000)
    #expect(AppOrdering.estimatedBytes("123B") == 123)
    #expect(AppOrdering.estimatedBytes("1.5 MB") == 1_500_000)
    #expect(AppOrdering.estimatedBytes("N/A") == nil)
    #expect(AppOrdering.estimatedBytes("N/A (Steam-managed)") == nil)
    #expect(AppOrdering.estimatedBytes("--") == nil)
    #expect(AppOrdering.estimatedBytes("") == nil)
    #expect(AppOrdering.estimatedBytes("1MB+ unknown") == nil)
}

@Test func applyFiltersBeforeSortingAndKeepsEmptyInputEmpty() throws {
    let empty = try decode([])
    #expect(AppInventoryFilter.apply(empty, query: "x", source: "Homebrew", size: .known, ordering: .size, descending: true).isEmpty)

    let apps = try fixture()
    let result = AppInventoryFilter.apply(apps, query: "gamma", source: "App", size: .unknown, ordering: .name, descending: false)
    #expect(result.map(\.name) == ["Gamma"])
}
