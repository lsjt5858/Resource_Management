import Foundation
import ResourceCore

#if !MOLE_MEMORY_CHECK
import Testing
@Test func softwareInventorySelectionRetainsFilteringAndStableOrder() throws {
    try checkAppInventorySelection()
}
#endif

func checkAppInventorySelection() throws {
    enum Failure: Error { case compositeFilter, sizeOrder, stableTie }
    let rows = try JSONDecoder().decode([InstalledApp].self, from: Data(#"""
    [
      {"name":"Alpha","bundle_id":"test.a","source":"Homebrew","uninstall_name":"alpha","path":"/fixture/a.app","size":"1 KB"},
      {"name":"Beta","bundle_id":"test.b","source":"App","uninstall_name":"beta","path":"/fixture/b.app","size":"0 B"},
      {"name":"Alpha","bundle_id":"test.c","source":"Homebrew","uninstall_name":"alpha-helper","path":"/fixture/c.app","size":"N/A"},
      {"name":"Beta","bundle_id":"test.d","source":"Homebrew","uninstall_name":"beta2","path":"/fixture/d.app","size":"0.001 MB"},
      {"name":"Beta","bundle_id":"test.e","source":"App","uninstall_name":"beta3","path":"/fixture/e.app","size":"1 GB"},
      {"name":"Alpha","bundle_id":"test.f","source":"Homebrew","uninstall_name":"dupe-key","path":"/fixture/a.app","size":"1 KB"}
    ]
    """#.utf8))
    // Compare the combined path with the independently composed filters and public ordering.
    for query in ["", " \nALPHA \t", "test.b", "dupe-key", "not-found"] {
        for source in [AppInventoryFilter.allSources, "App", "Homebrew", "unknown"] {
            for size in AppSizeFilter.allCases {
                for order in AppOrdering.allCases {
                    for desc in [false, true] {
                        let manual = rows.filter {
                            AppInventoryFilter.matchesQuery($0, query: query) &&
                            AppInventoryFilter.matchesSource($0, source: source) &&
                            AppInventoryFilter.matchesSize($0, filter: size)
                        }
                        let expected = order.arrange(manual, descending: desc).compactMap(\.bundle_id.text)
                        let actual = AppInventoryFilter.apply(rows, query: query, source: source, size: size,
                                                              ordering: order, descending: desc).compactMap(\.bundle_id.text)
                        guard actual == expected else { throw Failure.compositeFilter }
                    }
                }
            }
        }
    }
    guard AppOrdering.size.arrange(rows, descending: false).compactMap(\.bundle_id.text) == ["test.b", "test.a", "test.f", "test.d", "test.e", "test.c"],
          AppOrdering.size.arrange(rows, descending: true).compactMap(\.bundle_id.text) == ["test.e", "test.a", "test.f", "test.d", "test.b", "test.c"]
    else { throw Failure.sizeOrder }
    let homes = AppInventoryFilter.apply(rows, query: " Alpha ", source: "Homebrew", size: .known, ordering: .size, descending: false)
    guard homes.compactMap(\.bundle_id.text) == ["test.a", "test.f"] else { throw Failure.stableTie }
}
