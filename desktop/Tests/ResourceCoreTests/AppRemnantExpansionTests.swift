import Foundation
@testable import ResourceCore
import Testing

@Suite struct AppRemnantExpansionTests {
    private func writePlist(_ values: [String: String], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
        try data.write(to: url)
    }

    @Test func bundleIdentityCollectsMainAndHelperIdentifiersAndNames() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("identity-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("DoubaoWork.app")
        try writePlist(["CFBundleIdentifier": "com.work.pc.doubao", "CFBundleName": "DoubaoWork",
                        "CFBundleExecutable": "DoubaoWork"], to: app.appendingPathComponent("Contents/Info.plist"))
        try writePlist(["CFBundleIdentifier": "com.work.pc.doubao.browser", "CFBundleName": "DoubaoWork Browser",
                        "CFBundleExecutable": "DoubaoWork Browser"],
                       to: app.appendingPathComponent("Contents/Helpers/DoubaoWork Browser.app/Contents/Info.plist"))
        let identity = AppBundleIdentity.read(appPath: app.path, fallbackName: "豆包工作", fallbackBundleID: "com.work.pc.doubao")
        #expect(identity.bundleIDs.contains("com.work.pc.doubao"))
        #expect(identity.bundleIDs.contains("com.work.pc.doubao.browser"))
        #expect(identity.helperBundleIDs == ["com.work.pc.doubao.browser"])
        #expect(identity.names.contains("DoubaoWork"))
        #expect(identity.names.contains("豆包工作"))
        #expect(identity.names.contains("DoubaoWork Browser"))
        #expect(identity.diagnosticNames.contains("DoubaoWork Browser"))
    }

    @Test func scanUsesBundleNamesHelperIDsDiagnosticReportsAndMeasuresSizes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("remnants-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        func writeFile(_ relative: String, bytes: Int) throws {
            let url = root.appendingPathComponent(relative)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 7, count: bytes).write(to: url)
        }
        try writeFile("Library/Application Support/DoubaoWork/Cache/data.bin", bytes: 2048)
        try writeFile("Library/Caches/DoubaoWork/blob", bytes: 1024)
        try writeFile("Library/HTTPStorages/com.work.pc.doubao.browser/store", bytes: 512)
        try writeFile("Library/Preferences/com.work.pc.doubao.plist", bytes: 128)
        try writeFile("Library/Logs/DiagnosticReports/DoubaoWork Browser Helper-2026-01-01.ips", bytes: 256)
        try writeFile("Library/Logs/DiagnosticReports/OtherApp-2026-01-01.ips", bytes: 64)
        try writeFile("Library/Caches/SimilarDoubaoWork", bytes: 32)

        let identity = AppBundleIdentity(
            bundleIDs: ["com.work.pc.doubao", "com.work.pc.doubao.browser"],
            names: ["豆包工作", "DoubaoWork", "DoubaoWork Browser"],
            diagnosticNames: ["DoubaoWork Browser"]
        )
        let report = AppRemnantAudit.scan(
            root: root, appName: "豆包工作", bundleID: "com.work.pc.doubao",
            identity: identity, deadlineSeconds: 10
        )
        let paths = Set(report.findings.map(\.path))
        #expect(paths.contains("Library/Application Support/DoubaoWork"))
        #expect(paths.contains("Library/Caches/DoubaoWork"))
        #expect(paths.contains("Library/HTTPStorages/com.work.pc.doubao.browser"))
        #expect(paths.contains("Library/Preferences/com.work.pc.doubao.plist"))
        #expect(paths.contains("Library/Logs/DiagnosticReports/DoubaoWork Browser Helper-2026-01-01.ips"))
        #expect(!paths.contains("Library/Logs/DiagnosticReports/OtherApp-2026-01-01.ips"))
        #expect(!paths.contains("Library/Caches/SimilarDoubaoWork"))

        let cache = try #require(report.findings.first { $0.path == "Library/Caches/DoubaoWork" })
        #expect(cache.measuredBytes == 1024)
        let support = try #require(report.findings.first { $0.path == "Library/Application Support/DoubaoWork" })
        #expect((support.measuredBytes ?? 0) >= 2048)
        #expect(report.findings.first { $0.path == "Library/Preferences/com.work.pc.doubao.plist" }?.confidence == .bundleIDExact)
        #expect(report.findings.first { $0.path == "Library/Caches/DoubaoWork" }?.confidence == .nameOnly)
        #expect(report.checkedCategories.contains("诊断报告"))
    }
}
