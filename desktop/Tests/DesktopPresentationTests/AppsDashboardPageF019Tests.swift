import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

// F019 · 页面初始化兼容。`previewSizeFilter` 只在预览模式注入初始容量过滤；
// 正常模式忽略该参数。不启动应用、不读取宿主目录。

@Suite struct AppsDashboardPageF019Tests {
    @MainActor private static func makePage(preview: Bool, previewSizeFilter: AppSizeFilter?) -> AppsDashboardPage {
        AppsDashboardPage(
            active: .apps,
            preview: preview,
            scenario: .initial,
            apps: nil,
            onRefresh: {},
            navigate: { _ in },
            search: .constant(""),
            source: .constant("全部来源"),
            reverse: .constant(false),
            ordering: .constant(.name),
            previewSizeFilter: previewSizeFilter
        )
    }

    @MainActor @Test func defaultInitializerKeepsAllSizeFilter() {
        let page = Self.makePage(preview: false, previewSizeFilter: nil)
        #expect(page.sizeFilter == .all)
    }

    @MainActor @Test func previewAdoptsInjectedSizeFilter() {
        let page = Self.makePage(preview: true, previewSizeFilter: .unknown)
        #expect(page.sizeFilter == .unknown)
    }

    @MainActor @Test func productionModeIgnoresInjectedSizeFilter() {
        let page = Self.makePage(preview: false, previewSizeFilter: .unknown)
        #expect(page.sizeFilter == .all)
    }

    @MainActor @Test func previewWithNilFilterFallsBackToAll() {
        let page = Self.makePage(preview: true, previewSizeFilter: nil)
        #expect(page.sizeFilter == .all)
    }

    @MainActor @Test func previewSizeFilterMarksFiltersActive() {
        #expect(Self.makePage(preview: true, previewSizeFilter: .unknown).hasActiveFilters)
        #expect(!Self.makePage(preview: false, previewSizeFilter: nil).hasActiveFilters)
    }
}
