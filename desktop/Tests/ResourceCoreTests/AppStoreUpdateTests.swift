import Darwin
import Foundation
import Testing
@testable import ResourceCore

@Suite struct AppStoreUpdateTests {
    // MARK: - 版本比较

    @Test func dotVersionComparesNumericComponentsNotLexicographically() {
        #expect(DotVersion.compare("2.4.0", "1.8.2") == .orderedDescending)
        #expect(DotVersion.compare("1.8.2", "2.4.0") == .orderedAscending)
        #expect(DotVersion.compare("1.8.2", "1.8.2") == .orderedSame)
        // 组件按数值比较：1.10 高于 1.9；缺尾组件补 0。
        #expect(DotVersion.compare("1.10", "1.9") == .orderedDescending)
        #expect(DotVersion.compare("2.0", "2.0.0") == .orderedSame)
    }

    @Test func dotVersionRejectsAnyNonNumericOrMalformedComponent() {
        for bad in ["", "   ", "1.x", "1.", ".9", "abc", "1.0.3 (123)", "1_2", "1.0-beta", ".", "1..2"] {
            #expect(DotVersion.compare(bad, "1.0") == nil, "应拒绝：\(bad)")
            #expect(DotVersion.compare("1.0", bad) == nil, "应拒绝：\(bad)")
        }
    }

    // MARK: - 本机包读取

    @Test func readerReadsBundleIDVersionAndReceiptExistence() throws {
        let app = try makeApp(bundleID: "dev.example.preview.editor", version: "1.8.2", receipt: true)
        defer { try? FileManager.default.removeItem(at: app) }

        let result = AppStoreUpdateBundleReader.read(at: app)
        let appEntry = try #require(result.successValue)
        #expect(appEntry.bundleID == "dev.example.preview.editor")
        #expect(appEntry.marketingVersion == "1.8.2")
        #expect(appEntry.masReceiptPresent == true)
        #expect(appEntry.bundlePath.hasSuffix("Demo.app"))
    }

    @Test func readerReportsAbsentReceiptAsFalseWithoutReadingItsContents() throws {
        let app = try makeApp(bundleID: "dev.example.preview.editor", version: "1.8.2", receipt: false)
        defer { try? FileManager.default.removeItem(at: app) }

        let appEntry = try #require(AppStoreUpdateBundleReader.read(at: app).successValue)
        #expect(appEntry.masReceiptPresent == false)
    }

    @Test func readerFailsClosedOnMalformedOrIncompleteBundle() throws {
        let missingPlist = FileManager.default.temporaryDirectory
            .appendingPathComponent("appstore-update-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: missingPlist, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: missingPlist) }
        #expect(AppStoreUpdateBundleReader.read(at: missingPlist).failureValue == .invalidBundle)

        for (id, version, expected) in [
            (nil, "1.0", AppStoreUpdateUnavailable.missingBundleID),
            ("dev.example.editor", nil, AppStoreUpdateUnavailable.missingVersion)
        ] as [(String?, String?, AppStoreUpdateUnavailable)] {
            let app = try makeApp(bundleID: id, version: version, receipt: false)
            defer { try? FileManager.default.removeItem(at: app) }
            #expect(AppStoreUpdateBundleReader.read(at: app).failureValue == expected)
        }
    }

    @Test func readerDoesNotFollowReceiptSymlinkOrFifo() throws {
        let app = try makeApp(bundleID: "dev.example.preview.editor", version: "1.8.2", receipt: false)
        defer { try? FileManager.default.removeItem(at: app) }
        let receiptDir = app.appendingPathComponent("Contents/_MASReceipt")
        try FileManager.default.createDirectory(at: receiptDir, withIntermediateDirectories: true)
        let target = app.appendingPathComponent("Contents/real-receipt")
        try Data("x".utf8).write(to: target)
        let symlinkReceipt = receiptDir.appendingPathComponent("receipt")
        try FileManager.default.createSymbolicLink(at: symlinkReceipt, withDestinationURL: target)
        #expect(AppStoreUpdateBundleReader.read(at: app).successValue?.masReceiptPresent == false)

        let fifoApp = try makeApp(bundleID: "dev.example.preview.notes", version: "1.0", receipt: false)
        defer { try? FileManager.default.removeItem(at: fifoApp) }
        let fifoDir = fifoApp.appendingPathComponent("Contents/_MASReceipt")
        try FileManager.default.createDirectory(at: fifoDir, withIntermediateDirectories: true)
        let fifo = fifoDir.appendingPathComponent("receipt")
        #expect(mkfifo(fifo.path, 0o644) == 0)
        #expect(AppStoreUpdateBundleReader.read(at: fifoApp).successValue?.masReceiptPresent == false)
    }

    @Test func readerRejectsSymlinkedInfoPlist() throws {
        let app = try makeApp(bundleID: "dev.example.preview.editor", version: "1.8.2", receipt: false)
        defer { try? FileManager.default.removeItem(at: app) }
        let plist = app.appendingPathComponent("Contents/Info.plist")
        let target = app.appendingPathComponent("Contents/Info.plist.real")
        try FileManager.default.moveItem(at: plist, to: target)
        try FileManager.default.createSymbolicLink(at: plist, withDestinationURL: target)
        #expect(AppStoreUpdateBundleReader.read(at: app).failureValue == .invalidBundle)
    }

    // MARK: - Lookup 解析与核对

    @Test func reviewerMarksHigherRemoteVersionAsUpdateAvailable() throws {
        let local = sampleLocal(version: "1.8.2")
        let outcome = AppStoreLookupReviewer.evaluate(data: fixtureData(remoteVersion: "2.4.0"), selected: local)
        guard case .updateAvailable(let matchedLocal, let remote) = outcome else {
            Issue.record("应为有更新，实际：\(outcome)")
            return
        }
        #expect(matchedLocal == local)
        #expect(remote.bundleID == local.bundleID)
        #expect(remote.version == "2.4.0")
        #expect(remote.name == "预览样例编辑器")
        #expect(remote.seller == "示例开发者")
    }

    @Test func reviewerTreatsEqualOrHigherLocalVersionAsUpToDate() throws {
        let equal = AppStoreLookupReviewer.evaluate(
            data: fixtureData(remoteVersion: "1.8.2"), selected: sampleLocal(version: "1.8.2"))
        #expect(equal.isUpToDate)

        let newerLocal = AppStoreLookupReviewer.evaluate(
            data: fixtureData(remoteVersion: "1.7.0"), selected: sampleLocal(version: "1.8.2"))
        #expect(newerLocal.isUpToDate)
    }

    @Test func reviewerMapsStaleMismatchNonMacAndMalformedToUnavailable() throws {
        let local = sampleLocal(version: "1.8.2")

        let noMatch = AppStoreLookupReviewer.evaluate(
            data: Data(#"{"resultCount":0,"results":[]}"#.utf8), selected: local)
        #expect(noMatch.unavailableReason == .noMatch)

        let mismatch = AppStoreLookupReviewer.evaluate(
            data: fixtureData(remoteVersion: "2.0.0", bundleID: "dev.example.other"), selected: local)
        #expect(mismatch.unavailableReason == .bundleIDMismatch)

        let ios = AppStoreLookupReviewer.evaluate(
            data: fixtureData(remoteVersion: "2.0.0", kind: "software"), selected: local)
        #expect(ios.unavailableReason == .nonMacSoftware)

        let broken = AppStoreLookupReviewer.evaluate(data: Data("not json".utf8), selected: local)
        #expect(broken.unavailableReason == .invalidResponse)

        let badVersion = AppStoreLookupReviewer.evaluate(
            data: fixtureData(remoteVersion: "2.x"), selected: local)
        #expect(badVersion.unavailableReason == .unsupportedVersion)
    }

    @Test func reviewerRejectsEmptyShapeCountMismatchAndDuplicateRecords() throws {
        let local = sampleLocal(version: "1.8.2")

        let emptyObject = AppStoreLookupReviewer.evaluate(data: Data("{}".utf8), selected: local)
        #expect(emptyObject.unavailableReason == .invalidResponse)

        let missingResults = AppStoreLookupReviewer.evaluate(
            data: Data(#"{"resultCount":1}"#.utf8), selected: local)
        #expect(missingResults.unavailableReason == .invalidResponse)

        let mismatchCount = AppStoreLookupReviewer.evaluate(
            data: Data(#"{"resultCount":2,"results":[{"bundleId":"dev.example.preview.editor","kind":"mac-software","version":"2.4.0"}]}"#.utf8),
            selected: local)
        #expect(mismatchCount.unavailableReason == .invalidResponse)

        let duplicate = AppStoreLookupReviewer.evaluate(data: duplicateFixture(), selected: local)
        #expect(duplicate.unavailableReason == .invalidResponse)
    }

    @Test func requestBuilderKeepsOfficialHttpsGetBoundary() throws {
        let request = try AppStoreLookupHTTPClient.makeRequest(
            bundleID: "dev.example.preview.editor", country: "cn")
        let url = try #require(request.url)
        #expect(url.scheme == "https")
        #expect(url.host == "itunes.apple.com")
        #expect(url.path == "/lookup")
        #expect(request.httpMethod == "GET")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(items?.first { $0.name == "bundleId" }?.value == "dev.example.preview.editor")
        #expect(items?.first { $0.name == "country" }?.value == "cn")
        #expect(items?.first { $0.name == "entity" }?.value == "macSoftware")
        #expect(throws: AppStoreLookupError.transportFailed) {
            _ = try AppStoreLookupHTTPClient.makeRequest(bundleID: "", country: "cn")
        }
    }

    @Test func checkerForwardsSelectedBundleIDAndCountry() async {
        let local = sampleLocal(version: "1.8.2")
        let transport = RecordingTransport(result: .success(fixtureData(remoteVersion: "2.4.0")))
        _ = await AppStoreUpdateChecker.check(local: local, transport: transport)
        let requests = await transport.requests
        #expect(requests.count == 1)
        #expect(requests.first?.0 == local.bundleID)
        #expect(requests.first?.1 == "cn")
    }

    @Test func checkerMapsTransportFailuresToConservativeUnavailable() async throws {
        let local = sampleLocal(version: "1.8.2")

        let ok = await AppStoreUpdateChecker.check(
            local: local, transport: StubTransport(result: .success(fixtureData(remoteVersion: "2.4.0"))))
        #expect(ok.isUpdateAvailable)

        let timeout = await AppStoreUpdateChecker.check(
            local: local, transport: StubTransport(result: .failure(.timeout)))
        #expect(timeout.unavailableReason == .timeout)

        let tooLarge = await AppStoreUpdateChecker.check(
            local: local, transport: StubTransport(result: .failure(.tooLarge)))
        #expect(tooLarge.unavailableReason == .responseTooLarge)

        let failed = await AppStoreUpdateChecker.check(
            local: local, transport: StubTransport(result: .failure(.transportFailed)))
        #expect(failed.unavailableReason == .networkFailure)
    }

    @Test func requestSummaryShowsFixedDestinationFieldsAndRegion() {
        let request = AppStoreLookupRequest(bundleID: "dev.example.preview.editor", country: "cn")
        #expect(request.destination == "https://itunes.apple.com/lookup")
        #expect(request.sentFields.map(\.name) == ["bundleId", "country", "entity"])
        #expect(request.sentFields.first { $0.name == "country" }?.value == "cn")
        #expect(request.sentFields.first { $0.name == "entity" }?.value == "macSoftware")
    }

    // MARK: - 桩与 fixture

    private final class StubTransport: AppStoreLookupTransport, Sendable {
        private let result: Result<Data, AppStoreLookupError>
        init(result: Result<Data, AppStoreLookupError>) { self.result = result }
        func lookup(bundleID: String, country: String) async throws -> Data {
            switch result {
            case .success(let data): return data
            case .failure(let error): throw error
            }
        }
    }

    private actor RecordingTransport: AppStoreLookupTransport {
        private(set) var requests: [(bundleID: String, country: String)] = []
        private let result: Result<Data, AppStoreLookupError>
        init(result: Result<Data, AppStoreLookupError>) { self.result = result }
        func lookup(bundleID: String, country: String) async throws -> Data {
            requests.append((bundleID, country))
            switch result {
            case .success(let data): return data
            case .failure(let error): throw error
            }
        }
    }

    private static func sampleLocal(version: String) -> LocalMASApp {
        LocalMASApp(
            bundlePath: "/Applications/Demo.app",
            bundleID: "dev.example.preview.editor",
            marketingVersion: version,
            masReceiptPresent: true
        )
    }

    private func sampleLocal(version: String) -> LocalMASApp { Self.sampleLocal(version: version) }

    private func fixtureData(remoteVersion: String, bundleID: String = "dev.example.preview.editor",
                             kind: String = "mac-software") -> Data {
        let json = """
        {
          "resultCount": 1,
          "results": [{
            "bundleId": "\(bundleID)",
            "kind": "\(kind)",
            "version": "\(remoteVersion)",
            "trackName": "预览样例编辑器",
            "sellerName": "示例开发者",
            "trackViewUrl": "https://apps.apple.com/cn/app/id123456",
            "artistUrl": "https://developer.example/ignore"
          }]
        }
        """
        return Data(json.utf8)
    }

    private func duplicateFixture() -> Data {
        let json = """
        {
          "resultCount": 2,
          "results": [
            {"bundleId": "dev.example.preview.editor", "kind": "mac-software", "version": "2.4.0"},
            {"bundleId": "dev.example.preview.editor", "kind": "mac-software", "version": "2.5.0"}
          ]
        }
        """
        return Data(json.utf8)
    }

    private func makeApp(bundleID: String?, version: String?, receipt: Bool) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("appstore-update-\(UUID())/Demo.app", isDirectory: true)
        let contents = root.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        var plist: [String: String] = [:]
        if let bundleID { plist["CFBundleIdentifier"] = bundleID }
        if let version { plist["CFBundleShortVersionString"] = version }
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        if receipt {
            let receiptDir = contents.appendingPathComponent("_MASReceipt")
            try FileManager.default.createDirectory(at: receiptDir, withIntermediateDirectories: true)
            try Data("receipt-fixture".utf8).write(to: receiptDir.appendingPathComponent("receipt"))
        }
        return root
    }
}

private extension Result where Success == LocalMASApp, Failure == AppStoreUpdateUnavailable {
    var successValue: LocalMASApp? {
        guard case .success(let value) = self else { return nil }
        return value
    }
    var failureValue: AppStoreUpdateUnavailable? {
        guard case .failure(let error) = self else { return nil }
        return error
    }
}

private extension AppStoreUpdateOutcome {
    var isUpToDate: Bool {
        guard case .upToDate = self else { return false }
        return true
    }
    var isUpdateAvailable: Bool {
        guard case .updateAvailable = self else { return false }
        return true
    }
    var unavailableReason: AppStoreUpdateUnavailable? {
        guard case .unavailable(let reason) = self else { return nil }
        return reason
    }
}
