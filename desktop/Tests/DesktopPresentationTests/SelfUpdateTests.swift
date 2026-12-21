import Foundation
import Testing
@testable import ResourceManagement

@MainActor private final class MockSelfUpdateBackend: SelfUpdateBackend {
    var version = "1.0.0"
    var releases: Result<[SelfUpdateRelease], SelfUpdateError> = .success([])
    var openCalls: [URL] = []
    func currentVersion() -> String { version }
    func fetchReleases() async -> Result<[SelfUpdateRelease], SelfUpdateError> { releases }
    func open(_ url: URL) -> Bool { openCalls.append(url); return true }
}

@MainActor @Suite struct SelfUpdateTests {
    private func release(_ version: String, prerelease: Bool = false) -> SelfUpdateRelease {
        SelfUpdateRelease(
            version: version,
            tag: "V\(version)",
            isPrerelease: prerelease,
            notes: "notes \(version)",
            url: URL(string: "https://example.com/\(version)")!
        )
    }

    private func defaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "ResourceManagement.SelfUpdate.\(UUID())"))
    }

    @Test func selfUpdateChecksLatestStableAndBetaByChannel() async throws {
        let backend = MockSelfUpdateBackend()
        backend.version = "1.0.0"
        backend.releases = .success([release("1.2.0"), release("2.0.0-beta", prerelease: true)])
        let controller = SelfUpdateController(backend: backend, defaults: try defaults())
        let stable = await controller.check()
        guard case .available(let current, let rel) = stable else {
            Issue.record("expected available stable release")
            return
        }
        #expect(current == "1.0.0")
        #expect(rel.version == "1.2.0")
        controller.channel = .beta
        let beta = await controller.check()
        guard case .available(_, let betaRel) = beta else {
            Issue.record("expected available beta release")
            return
        }
        #expect(betaRel.version == "2.0.0-beta")
        #expect(controller.openLatestRelease())
        #expect(backend.openCalls.count == 1)
    }

    @Test func selfUpdateReportsUpToDateFailureAndVersionComparison() async throws {
        let backend = MockSelfUpdateBackend()
        backend.version = "1.2.0"
        backend.releases = .success([release("1.2.0")])
        let controller = SelfUpdateController(backend: backend, defaults: try defaults())
        let upToDate = await controller.check()
        #expect(upToDate.title.contains("已是最新版本"))
        backend.releases = .failure(.network("offline"))
        let failed = await controller.check()
        #expect(failed.title.contains("offline"))
        #expect(!controller.openLatestRelease())
        #expect(SelfUpdateController.compare("2.0.0-beta.10", "2.0.0-beta.2") == .orderedDescending)
        #expect(SelfUpdateController.compare("2.0.0-rc.1", "2.0.0") == .orderedAscending)
        #expect(GitHubSelfUpdateBackend.desktopVersion(for: "V2.0.0-linux") == nil)
        #expect(GitHubSelfUpdateBackend.desktopVersion(for: "V2.0.0") == nil)
        #expect(GitHubSelfUpdateBackend.desktopVersion(for: "desktop-v2.0.0-windows") == nil)
        #expect(GitHubSelfUpdateBackend.desktopVersion(for: "desktop-v2.0.0-rc.2") == "2.0.0-rc.2")
        backend.version = ""
        #expect((await controller.check()).title.contains("缺少"))
        #expect(SelfUpdateController.compare("1.10.0", "1.9.9") == .orderedDescending)
        #expect(SelfUpdateController.compare("V1.2.0", "1.2") == .orderedSame)
        #expect(GitHubSelfUpdateBackend.normalizeVersion("v2.0.0") == "2.0.0")
    }
}
