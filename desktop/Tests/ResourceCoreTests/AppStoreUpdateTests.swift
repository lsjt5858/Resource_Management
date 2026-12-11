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
        let outcome = AppStoreLookupReviewer.evaluate(
            data: fixtureData(remoteVersion: "2.4.0"), selected: local, currentSystemVersion: "14.0")
        guard case .updateAvailable(let matchedLocal, let remote, let requirement) = outcome else {
            Issue.record("应为有更新，实际：\(outcome)")
            return
        }
        #expect(matchedLocal == local)
        #expect(remote.bundleID == local.bundleID)
        #expect(remote.version == "2.4.0")
        #expect(remote.name == "预览样例编辑器")
        #expect(remote.seller == "示例开发者")
        #expect(remote.minimumOSVersion == nil)
        #expect(requirement == .unknown)
    }

    @Test func reviewerTreatsEqualOrHigherLocalVersionAsUpToDate() throws {
        let equal = AppStoreLookupReviewer.evaluate(
            data: fixtureData(remoteVersion: "1.8.2"), selected: sampleLocal(version: "1.8.2"),
            currentSystemVersion: "14.0")
        #expect(equal.isUpToDate)

        let newerLocal = AppStoreLookupReviewer.evaluate(
            data: fixtureData(remoteVersion: "1.7.0"), selected: sampleLocal(version: "1.8.2"),
            currentSystemVersion: "14.0")
        #expect(newerLocal.isUpToDate)
    }

    @Test func reviewerMapsStaleMismatchNonMacAndMalformedToUnavailable() throws {
        let local = sampleLocal(version: "1.8.2")

        let noMatch = AppStoreLookupReviewer.evaluate(
            data: Data(#"{"resultCount":0,"results":[]}"#.utf8), selected: local,
            currentSystemVersion: "14.0")
        #expect(noMatch.unavailableReason == .noMatch)

        let mismatch = AppStoreLookupReviewer.evaluate(
            data: fixtureData(remoteVersion: "2.0.0", bundleID: "dev.example.other"), selected: local,
            currentSystemVersion: "14.0")
        #expect(mismatch.unavailableReason == .bundleIDMismatch)

        let ios = AppStoreLookupReviewer.evaluate(
            data: fixtureData(remoteVersion: "2.0.0", kind: "software"), selected: local,
            currentSystemVersion: "14.0")
        #expect(ios.unavailableReason == .nonMacSoftware)

        let broken = AppStoreLookupReviewer.evaluate(
            data: Data("not json".utf8), selected: local, currentSystemVersion: "14.0")
        #expect(broken.unavailableReason == .invalidResponse)

        let badVersion = AppStoreLookupReviewer.evaluate(
            data: fixtureData(remoteVersion: "2.x"), selected: local, currentSystemVersion: "14.0")
        #expect(badVersion.unavailableReason == .unsupportedVersion)
    }

    @Test func reviewerRejectsEmptyShapeCountMismatchAndDuplicateRecords() throws {
        let local = sampleLocal(version: "1.8.2")

        let emptyObject = AppStoreLookupReviewer.evaluate(
            data: Data("{}".utf8), selected: local, currentSystemVersion: "14.0")
        #expect(emptyObject.unavailableReason == .invalidResponse)

        let missingResults = AppStoreLookupReviewer.evaluate(
            data: Data(#"{"resultCount":1}"#.utf8), selected: local, currentSystemVersion: "14.0")
        #expect(missingResults.unavailableReason == .invalidResponse)

        let mismatchCount = AppStoreLookupReviewer.evaluate(
            data: Data(#"{"resultCount":2,"results":[{"bundleId":"dev.example.preview.editor","kind":"mac-software","version":"2.4.0"}]}"#.utf8),
            selected: local, currentSystemVersion: "14.0")
        #expect(mismatchCount.unavailableReason == .invalidResponse)

        let duplicate = AppStoreLookupReviewer.evaluate(
            data: duplicateFixture(), selected: local, currentSystemVersion: "14.0")
        #expect(duplicate.unavailableReason == .invalidResponse)
    }

    @Test func reviewerRejectsLiveStyleIOSCatalogRecordAsNonMac() throws {
        // 去敏自 2026-12-11 一次受控 opt-in 实测（HTTP 200，12507 字节）：中国区
        // Lookup 对公开 ID com.apple.iMovie 返回的是 kind=software 的 iOS/iPadOS
        // 目录条目；响应里的 trackViewUrl 等链接字段一律不收录、不解析。平台区分
        // 佐证：Apple 开发者论坛 thread/838845（Mac App = mac-software，
        // iOS 目录 = software）。
        let liveShape = Data("""
        {
          "resultCount": 1,
          "results": [{
            "bundleId": "com.apple.iMovie",
            "kind": "software",
            "version": "3.0.6",
            "trackName": "iMovie 剪辑",
            "sellerName": "Apple Distribution International"
          }]
        }
        """.utf8)
        let local = LocalMASApp(
            bundlePath: "/示例/iMovie.app", bundleID: "com.apple.iMovie",
            marketingVersion: "0.0.1", masReceiptPresent: false)
        let outcome = AppStoreLookupReviewer.evaluate(
            data: liveShape, selected: local, currentSystemVersion: "14.0")
        #expect(outcome.unavailableReason == .nonMacSoftware)
    }

    @Test func reviewerAcceptsLiveStyleMacSoftwareRecordAsUpdateAvailable() throws {
        // 去敏自 2026-12-11 受控 opt-in 实测（HTTP 200，6026 字节）：中国区 Lookup
        // 对 com.apple.FinalCut 返回 kind=mac-software 的 Mac 条目，远端 13.0 高于
        // 占位本机 0.0.1。响应里的 trackViewUrl 等链接字段不收录、不解析。
        let liveShape = Data("""
        {
          "resultCount": 1,
          "results": [{
            "bundleId": "com.apple.FinalCut",
            "kind": "mac-software",
            "version": "13.0",
            "trackName": "Final Cut Pro",
            "sellerName": "Apple Distribution International"
          }]
        }
        """.utf8)
        let local = LocalMASApp(
            bundlePath: "/示例/com.apple.FinalCut.app", bundleID: "com.apple.FinalCut",
            marketingVersion: "0.0.1", masReceiptPresent: false)
        let outcome = AppStoreLookupReviewer.evaluate(
            data: liveShape, selected: local, currentSystemVersion: "14.0")
        guard case .updateAvailable(let matchedLocal, let remote, let requirement) = outcome else {
            Issue.record("应为有更新，实际：\(outcome)")
            return
        }
        #expect(matchedLocal == local)
        #expect(remote.bundleID == "com.apple.FinalCut")
        #expect(remote.version == "13.0")
        #expect(remote.name == "Final Cut Pro")
        #expect(remote.seller == "Apple Distribution International")
        // 该去敏 fixture 未收录最低系统字段，结论应为未知，不猜满足。
        #expect(remote.minimumOSVersion == nil)
        #expect(requirement == .unknown)
    }

    @Test func requirementComparesRemoteMinimumAgainstInjectedSystemVersion() {
        #expect(AppStoreLookupReviewer.requirement(remoteMinimum: "12.0", currentSystemVersion: "14.0") == .met)
        #expect(AppStoreLookupReviewer.requirement(remoteMinimum: "14.0", currentSystemVersion: "14.0") == .met)
        #expect(AppStoreLookupReviewer.requirement(remoteMinimum: "14.1", currentSystemVersion: "14.0") == .notMet)
        #expect(AppStoreLookupReviewer.requirement(remoteMinimum: "16.0", currentSystemVersion: "14.0") == .notMet)
    }

    @Test func requirementIsUnknownWhenFieldMissingOrEitherVersionMalformed() {
        #expect(AppStoreLookupReviewer.requirement(remoteMinimum: nil, currentSystemVersion: "14.0") == .unknown)
        #expect(AppStoreLookupReviewer.requirement(remoteMinimum: "   ", currentSystemVersion: "14.0") == .unknown)
        #expect(AppStoreLookupReviewer.requirement(remoteMinimum: "13.x", currentSystemVersion: "14.0") == .unknown)
        #expect(AppStoreLookupReviewer.requirement(remoteMinimum: "13.0", currentSystemVersion: "") == .unknown)
        #expect(AppStoreLookupReviewer.requirement(remoteMinimum: "13.0", currentSystemVersion: "14.0 (23A12)") == .unknown)
    }

    @Test func evaluateAttachesMetNotMetAndUnknownRequirementToMacOutcome() throws {
        let local = sampleLocal(version: "1.8.2")

        let met = AppStoreLookupReviewer.evaluate(
            data: fixtureData(remoteVersion: "2.4.0", minimumOS: "12.0"),
            selected: local, currentSystemVersion: "14.0")
        guard case .updateAvailable(_, let metRemote, let metRequirement) = met else {
            Issue.record("应为有更新，实际：\(met)"); return
        }
        #expect(metRemote.minimumOSVersion == "12.0")
        #expect(metRequirement == .met)

        let notMet = AppStoreLookupReviewer.evaluate(
            data: fixtureData(remoteVersion: "2.4.0", minimumOS: "16.0"),
            selected: local, currentSystemVersion: "14.0")
        guard case .updateAvailable(_, let notMetRemote, let notMetRequirement) = notMet else {
            Issue.record("应为有更新，实际：\(notMet)"); return
        }
        #expect(notMetRemote.minimumOSVersion == "16.0")
        #expect(notMetRequirement == .notMet)

        let unknown = AppStoreLookupReviewer.evaluate(
            data: fixtureData(remoteVersion: "2.4.0", minimumOS: "13.x"),
            selected: local, currentSystemVersion: "14.0")
        guard case .updateAvailable(_, let unknownRemote, let unknownRequirement) = unknown else {
            Issue.record("应为有更新，实际：\(unknown)"); return
        }
        #expect(unknownRemote.minimumOSVersion == "13.x")
        // 字段不可解析：版本更新结论照常，要求档位保守归未知，不误报满足。
        #expect(unknownRequirement == .unknown)
    }

    @Test func malformedMinimumOsVersionTypeFallsBackToUnknownWithoutBlockingUpdate() throws {
        let local = sampleLocal(version: "1.8.2")
        // 远端最低字段是数字 / 对象 / 数组等错类型：fail-soft 为 nil，要求归未知，
        // 但版本更新比较与其余字段校验照常进行，不误判整条响应非法。
        let rawFields = ["26.6", "{\"value\":\"26.6\"}", "[\"26.6\"]"]
        for raw in rawFields {
            let data = Data("""
            {
              "resultCount": 1,
              "results": [{
                "bundleId": "dev.example.preview.editor",
                "kind": "mac-software",
                "version": "2.4.0",
                "trackName": "预览样例编辑器",
                "sellerName": "示例开发者",
                "minimumOsVersion": \(raw)
              }]
            }
            """.utf8)
            let outcome = AppStoreLookupReviewer.evaluate(
                data: data, selected: local, currentSystemVersion: "14.0")
            guard case .updateAvailable(_, let remote, let requirement) = outcome else {
                Issue.record("应为有更新，实际：\(outcome)"); return
            }
            #expect(remote.minimumOSVersion == nil)
            #expect(requirement == .unknown)
        }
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

    // MARK: - 受控联网取证（默认不跑；仅当 RESOURCE_LIVE_LOOKUP=1 时发一次请求）
    //
    // 只允许两个写死的公开样例 ID，不读取、不上送本机任何应用清单：
    // - com.apple.iMovie：Apple Platform Deployment《Bundle IDs for iPhone
    //   and iPad Apple apps》列出的 iOS/iPadOS 目录条目。
    // - com.apple.FinalCut：旧版/永久授权 Final Cut Pro 的 Mac 包 ID（App Item
    //   ID 424389933，原生 macOS； reproduced crash report 标识与 FCP Cafe
    //   2026-01-29 公开报道旁证）。订阅版 Creator Studio 为 com.apple.FinalCutApp，
    //   列入 Deployment 指南的 iPhone/iPad 表。Apple 官方《Get the bundle ID for
    //   a Mac app》只给读取 CFBundleIdentifier 的方法，不发布固定 Mac ID 列表；
    //   是否在架、平台类型以官方 Lookup 响应为最终裁决。

    private static let liveAllowedBundleIDs = ["com.apple.iMovie", "com.apple.FinalCut"]

    @Test func liveLookupFixedPublicSampleOnlyWhenOptedIn() async throws {
        guard ProcessInfo.processInfo.environment["RESOURCE_LIVE_LOOKUP"] == "1" else { return }
        let requestedID = ProcessInfo.processInfo.environment["RESOURCE_LIVE_BUNDLE_ID"]
            ?? "com.apple.FinalCut"
        guard Self.liveAllowedBundleIDs.contains(requestedID) else {
            Issue.record("未在允许清单内的样例 ID：\(requestedID)")
            return
        }
        let sampleID = requestedID
        let client = AppStoreLookupHTTPClient(timeout: 5, responseCap: 64 * 1024)
        let request = try AppStoreLookupHTTPClient.makeRequest(bundleID: sampleID, country: "cn")
        print("[live] GET \(request.url?.absoluteString ?? "")")

        let data: Data
        let status: Int
        do {
            let fetched = try await client.fetch(bundleID: sampleID, country: "cn")
            data = fetched.data
            status = fetched.response.statusCode
        } catch {
            print("[live] transport error=\(error)")
            throw error
        }
        print("[live] HTTP \(status), bytes=\(data.count)")

        let snapshot = try? JSONDecoder().decode(LiveResponse.self, from: data)
        let record = snapshot?.results?.first
        print("[live] resultCount=\(snapshot?.resultCount ?? -1), kind=\(record?.kind ?? "nil"), " +
              "version=\(record?.version ?? "nil"), bundleId=\(record?.bundleId ?? "nil"), " +
              "name=\(record?.trackName ?? "nil"), seller=\(record?.sellerName ?? "nil"), " +
              "minOs=\(record?.minimumOsVersion ?? "nil"), minOS=\(record?.minimumOSVersion ?? "nil"), " +
              "minSystem=\(record?.minimumSystemVersion ?? "nil"), minMacOS=\(record?.minimumMacOSVersion ?? "nil")")

        let local = LocalMASApp(
            bundlePath: "/示例/\(sampleID).app", bundleID: sampleID,
            marketingVersion: "0.0.1", masReceiptPresent: false)
        let outcome = AppStoreLookupReviewer.evaluate(
            data: data, selected: local, currentSystemVersion: "14.0")
        print("[live] outcome=\(outcome)")

        #expect(status == 200)
        if let record {
            // 同 ID 核对：返回条目必须与所选 Bundle ID 一致。
            #expect(record.bundleId == sampleID)
            switch record.kind {
            case "mac-software":
                // 正向 Mac 分支：必须落入可比较的已最新/有更新结论，不得误判不可用。
                #expect(outcome.isUpdateAvailable || outcome.isUpToDate)
            default:
                #expect(outcome.unavailableReason == .nonMacSoftware)
            }
        } else {
            // 无匹配：如实归入 noMatch，不猜平台或版本。
            #expect(outcome.unavailableReason == .noMatch)
        }
    }

    @Test func requestSummaryShowsFixedDestinationFieldsAndRegion() {
        let request = AppStoreLookupRequest(bundleID: "dev.example.preview.editor", country: "cn")
        #expect(request.destination == "https://itunes.apple.com/lookup")
        #expect(request.sentFields.map(\.name) == ["bundleId", "country", "entity"])
        #expect(request.sentFields.first { $0.name == "country" }?.value == "cn")
        #expect(request.sentFields.first { $0.name == "entity" }?.value == "macSoftware")
    }

    private struct LiveRecord: Decodable {
        let bundleId: String?
        let kind: String?
        let version: String?
        let trackName: String?
        let sellerName: String?
        // 候选最低系统字段：legacy Lookup 常见 minimumOsVersion；其余拼写仅取证打印。
        let minimumOsVersion: String?
        let minimumOSVersion: String?
        let minimumSystemVersion: String?
        let minimumMacOSVersion: String?
    }

    private struct LiveResponse: Decodable {
        let resultCount: Int?
        let results: [LiveRecord]?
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
                             kind: String = "mac-software", minimumOS: String? = nil) -> Data {
        let minField = minimumOS.map { ",\n            \"minimumOsVersion\": \"\($0)\"" } ?? ""
        let json = """
        {
          "resultCount": 1,
          "results": [{
            "bundleId": "\(bundleID)",
            "kind": "\(kind)",
            "version": "\(remoteVersion)",
            "trackName": "预览样例编辑器",
            "sellerName": "示例开发者"\(minField),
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
