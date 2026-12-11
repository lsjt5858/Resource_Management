import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@Suite struct AppStoreUpdatePageTests {
    @Test func previewScenariosMapToDeterministicOutcomes() {
        #expect(AppStoreUpdatePage(preview: true, scenario: .initial).sample == .notSelected)
        guard case .updateAvailable = AppStoreUpdatePage(preview: true, scenario: .result).sample else {
            Issue.record(".result 应为有更新")
            return
        }
        guard case .upToDate = AppStoreUpdatePage(preview: true, scenario: .empty).sample else {
            Issue.record(".empty 应为无更高版本")
            return
        }
        guard case .unavailable = AppStoreUpdatePage(preview: true, scenario: .failure).sample else {
            Issue.record(".failure 应为不可用")
            return
        }
        // 非预览不从样例取状态：始终回到初始未查。
        #expect(AppStoreUpdatePage(preview: false, scenario: .result).sample == .notSelected)
    }

    @Test func resultSampleKeepsLocalAndRemoteVersionsApart() throws {
        let page = AppStoreUpdatePage(preview: true, scenario: .result)
        guard case .updateAvailable(let local, let remote) = page.sample else {
            Issue.record("应为有更新")
            return
        }
        #expect(local.bundleID == remote.bundleID)
        #expect(local.marketingVersion == "1.8.2")
        #expect(remote.version == "2.4.0")
        #expect(remote.name == "预览样例编辑器")
    }

    @Test func emptySampleReportsNoHigherVersion() throws {
        let page = AppStoreUpdatePage(preview: true, scenario: .empty)
        guard case .upToDate(let local, let remote) = page.sample else {
            Issue.record("应为无更高版本")
            return
        }
        #expect(local.marketingVersion == remote.version)
    }

    @Test func failureSampleIsConservativeUnavailable() throws {
        let page = AppStoreUpdatePage(preview: true, scenario: .failure)
        guard case .unavailable(let reason) = page.sample else {
            Issue.record("应为不可用")
            return
        }
        #expect(reason == .noMatch)
        #expect(!reason.title.isEmpty)
    }
}
