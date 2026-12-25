import Foundation
@testable import ResourceCore
import Testing

@Suite struct AppSizeBackfillTests {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("app-size-backfill-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func appRow(_ path: String, size: AppField) -> InstalledApp {
        InstalledApp(name: URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent,
                     path: path, bundleID: .value("org.example.app"), source: .value("App"),
                     uninstallName: .value("App"), size: size)
    }

    @Test func formattedSizeMatchesCLIUnits() {
        #expect(AppSizeBackfill.formattedSize(kilobytes: 0) == nil)
        #expect(AppSizeBackfill.formattedSize(kilobytes: 4) == "4KB")
        #expect(AppSizeBackfill.formattedSize(kilobytes: 1024) == "1.0MB")
        #expect(AppSizeBackfill.formattedSize(kilobytes: 1_048_576) == "1.07GB")
    }

    @Test func unknownSizeDetectionKeepsKnownAndSteamManagedRows() {
        #expect(AppSizeBackfill.needsSize(appRow("/Applications/A.app", size: .unknown)))
        #expect(AppSizeBackfill.needsSize(appRow("/Applications/A.app", size: .value("--"))))
        #expect(AppSizeBackfill.needsSize(appRow("/Applications/A.app", size: .value("N/A"))))
        #expect(AppSizeBackfill.needsSize(appRow("/Applications/A.app", size: .value("Unknown"))))
        #expect(!AppSizeBackfill.needsSize(appRow("/Applications/A.app", size: .value("120MB"))))
        #expect(!AppSizeBackfill.needsSize(appRow("/Applications/A.app", size: .value("N/A (Steam-managed)"))))
        #expect(!AppSizeBackfill.needsSize(appRow("/Applications/A.app", size: .invalid)))
    }

    @Test func measuresOnlyUnknownMainBundlesAndSkipsLinksAndContainers() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let app = root.appendingPathComponent("Measured.app", isDirectory: true)
        try fm.createDirectory(at: app.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
        try Data(repeating: 0x5A, count: 2 * 1024 * 1024).write(to: app.appendingPathComponent("Contents/Resources/payload.bin"))
        let link = root.appendingPathComponent("Linked.app")
        try fm.createSymbolicLink(at: link, withDestinationURL: app)
        let containerApp = root.appendingPathComponent("Library/Containers/io.playcover.PlayCover/Applications/Game.app", isDirectory: true)
        try fm.createDirectory(at: containerApp, withIntermediateDirectories: true)
        let missing = root.appendingPathComponent("Missing.app")
        let known = appRow(app.path, size: .value("12MB"))
        let measured = [
            appRow(app.path, size: .value("N/A")),
            known,
            appRow(root.appendingPathComponent("Steam.app").path, size: .value("N/A (Steam-managed)")),
            appRow(link.path, size: .value("--")),
            appRow(containerApp.path, size: .value("N/A")),
            appRow(missing.path, size: .unknown)
        ]
        let sizes = await AppSizeBackfill.measureUnknownSizes(apps: measured)
        #expect(Set(sizes.keys) == [app.path])
        let size = try #require(sizes[app.path])
        #expect(AppOrdering.estimatedBytes(size) != nil)
        let updated = measured.map { row in
            AppSizeBackfill.needsSize(row) ? (sizes[row.path].map { row.withSize($0) } ?? row) : row
        }
        #expect(updated[0].size == .value(size))
        #expect(updated[1].size == .value("12MB"))
        #expect(updated[2].size == .value("N/A (Steam-managed)"))
        #expect(updated[3].size == .value("--"))
        #expect(updated[4].size == .value("N/A"))
        #expect(updated[5].size == .unknown)

        #expect(await AppSizeBackfill.measure(path: app.path, timeout: 0) == nil)
        #expect(await AppSizeBackfill.measure(path: missing.path) == nil)
        #expect(await AppSizeBackfill.measure(path: link.path) == nil)
        #expect(await AppSizeBackfill.measure(path: containerApp.path) == nil)
    }
}
