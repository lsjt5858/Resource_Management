import AppKit
import ResourceCore
import SwiftUI
import Testing
@testable import ResourceManagement

@Suite @MainActor struct SoftwareUpdateReplicaTests {
    @Test func latestVendorBuildsRequireExactIdentityVersionAndTrustedDestination() throws {
        let local = LocalMASApp(bundlePath: "/Applications/Lens.app", bundleID: "com.electron.kontena-lens",
                                marketingVersion: "2026.10.261408-latest", masReceiptPresent: false)
        let data = Data(#"{"token":"lens","version":"2026.12.180832","url":"https://api.k8slens.dev/binaries/Lens-2026.12.180832-latest-arm64.dmg","variations":{"tahoe":{"url":"https://api.k8slens.dev/binaries/Lens-2026.12.180832-latest.dmg"}}}"#.utf8)
        let product = try #require(UpdateProduct(bundleID: local.bundleID))
        let found = try product.review(data, local: local, arm: true, system: "tahoe")
        guard case .updateAvailable(_, let remote, _) = found.outcome else { Issue.record("应识别 Lens 后缀版本"); return }
        #expect(remote.version == "2026.12.180832-latest")
        #expect(found.download?.lastPathComponent.hasSuffix("-arm64.dmg") == true)
        #expect(try product.review(data, local: local, arm: false, system: "tahoe").download?.lastPathComponent == "Lens-2026.12.180832-latest.dmg")
        #expect(UpdateProduct(bundleID: local.bundleID + ".helper") == nil)
        let alien = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "api.k8slens.dev", with: "wrong.example").utf8)
        #expect(throws: (any Error).self) { try product.review(alien, local: local, arm: true, system: "tahoe") }
    }

    @Test func installedListUsesRealSizeDatesAndStableFilters() {
        let first = InstalledApp(name: "A", path: "/Applications/A.app", bundleID: .value("com.google.Chrome"), size: .value("1 GB"))
        let second = InstalledApp(name: "B", path: "/Applications/B.app", source: .value("App Store"), size: .value("900 KB"))
        let unknown = InstalledApp(name: "C", path: "/Applications/C.app")
        let page = AppStoreUpdatePage(preview: false, scenario: .initial, apps: [unknown, second, first], metadata: [
            first.path: .init(version: "3", installedAt: Date(timeIntervalSince1970: 10), lastUsedAt: Date(timeIntervalSince1970: 100)),
            second.path: .init(version: "2", installedAt: Date(timeIntervalSince1970: 50), lastUsedAt: Date(timeIntervalSince1970: 20))])
        #expect(page.rows(matching: "", sort: .size, reverse: true).map(\.name) == ["A","B","C"])
        #expect(page.rows(matching: "", sort: .recent).map(\.name) == ["B","A","C"])
        #expect(page.rows(matching: "", sort: .installed).map(\.name) == ["A","B","C"])
        #expect(page.rows(matching: "CHROME", filter: .vendor).map(\.id) == [first.id])
        #expect(page.rows(matching: "", filter: .store).map(\.id) == [second.id])
    }

    @Test func batchUpdateHandoffsDeduplicateTheStoreAndRejectAReplacedApp() {
        final class Sink: UpdateURLOpening {
            var urls: [URL] = []
            func open(_ url: URL) -> Bool { urls.append(url); return true }
        }
        let sink = Sink(), mac = AppStoreUpdatePage.sampleLocal
        let controller = UpdateHandoffController(opener: sink)
        func check(_ app: LocalMASApp, _ product: UpdateProduct? = nil) -> AppStoreUpdateCheckModel.Check {
            .init(local: app, outcome: .updateAvailable(local: app, remote: AppStoreUpdatePage.sampleRemote(version: "2.0", minimumOS: nil), requirement: .met), product: product)
        }
        let ide = LocalMASApp(bundlePath: "/Applications/PyCharm.app", bundleID: "com.jetbrains.pycharm", marketingVersion: "1.0", masReceiptPresent: false)
        let gone = LocalMASApp(bundlePath: "/Applications/Missing.app", bundleID: "unknown", marketingVersion: "1", masReceiptPresent: true)
        controller.handoff([check(mac), check(ide,.pycharm), check(mac), check(gone)]) { url in
            if url.path == mac.bundlePath { return .success(mac) }
            if url.path == ide.bundlePath { return .success(ide) }
            return .failure(.invalidBundle)
        }
        #expect(sink.urls == [UpdateHandoffController.appStoreUpdatesURL, URL(fileURLWithPath: ide.bundlePath)])
        #expect(controller.lastMessage?.contains("1 项未交接") == true)
    }

    @Test func toolUpdatesChooseTheOwningManagerAndExactTarget() {
        let npm = ManagedCLITool(kind: .npmCodex, prefix: "/opt/homebrew", local: "0.155.1")
        #expect(npm.arguments(version: "0.180.0")?.last == "@openai/codex@0.180.0")
        #expect(npm.arguments(version: "0.155.1") == nil)
        #expect(npm.arguments(version: "--global") == nil)
        let cask = ManagedCLITool(kind: .android, prefix: "/opt/homebrew", local: "36.0.2")
        #expect(cask.arguments(version: "37.0.3") == ["upgrade", "--cask", "android-platform-tools"])
    }

    @Test func automaticScanChecksReceiptBackedAppsOnlyAndReusesTheWindowCache() async throws {
        actor Tape: AppStoreLookupTransport {
            var calls: [String] = []
            func lookup(bundleID: String, country: String) async throws -> Data {
                calls.append(bundleID)
                return Data(#"{"resultCount":1,"results":[{"bundleId":"dev.example.receipt","kind":"mac-software","version":"2.0","minimumOsVersion":"9999.0"}]}"#.utf8)
            }
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func create(_ name: String, receipt: Bool) throws -> InstalledApp {
            let url = root.appendingPathComponent(name + ".app"), contents = url.appendingPathComponent("Contents")
            let id = "dev.example." + name
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier":id, "CFBundleShortVersionString":"1.0"],
                                               format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
            if receipt {
                let dir = contents.appendingPathComponent("_MASReceipt")
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
                try Data().write(to: dir.appendingPathComponent("receipt"))
            }
            return InstalledApp(name: name, path: url.path, bundleID: .value(id))
        }
        let store = try create("receipt", receipt: true), unknown = try create("unknown", receipt: false)
        let tape = Tape(), items = [store,unknown]
        let model = AppStoreUpdateCheckModel(transport: tape)
        await model.scan(items)?.value
        let page = AppStoreUpdatePage(preview: false, scenario: .initial, model: model, apps: items)
        #expect(page.rows(matching: "").allSatisfy { !$0.available })
        #expect(model.checks[unknown.path] == nil)
        await model.scan(items)?.value
        #expect(await tape.calls == ["dev.example.receipt"])
        await model.scan(items, force: true)?.value
        #expect(await tape.calls == ["dev.example.receipt","dev.example.receipt"])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RESOURCE_LIVE_UPDATE_REPLICA"] == "1"))
    func realReferenceAppsPopulateUpdateGroupsAndRenderWithoutInstalling() async throws {
        let scan = NativeAppInventory.scan(previous: SoftwareInventoryCache.load(), roots: [URL(fileURLWithPath: "/Applications")])
        let model = AppStoreUpdateCheckModel()
        let ids = Set(["com.electron.kontena-lens","com.kingsoft.wpsoffice.mac","com.tencent.xinWeChat","com.google.Chrome","com.jetbrains.pycharm","com.quark.clouddrive.desktop"])
        let referenceApps = scan.apps.filter { ids.contains($0.bundle_id.text ?? "") }
        try #require(referenceApps.count == 6, "此真机对照入口要求安装图中的六款应用")
        await model.scan(scan.apps)?.value
        let tools = CommandLineUpdateController.shared
        await tools.checkKnownTools()
        let page = AppStoreUpdatePage(preview: false, scenario: .initial, model: model, apps: scan.apps, metadata: scan.metadata)
        for app in referenceApps {
            let check = try #require(model.checks[app.path])
            switch check.outcome {
            case .updateAvailable(let local, let remote, _), .upToDate(let local, let remote, _):
                print("Verified \(app.name): \(local.marketingVersion) → \(remote.version)")
            default: Issue.record("公开渠道无可核实结果：\(app.name) \(check.outcome)")
            }
        }
        print("Inventory \(scan.apps.count); offers \(page.rows(matching: "").filter(\.available).count); tools \(tools.items.map(\.name))")
        #expect(Set(tools.items.map(\.name)).isSuperset(of: ["Codex", "android-platform-tools"]))
        if let path = ProcessInfo.processInfo.environment["RESOURCE_REPLICA_PNG"] {
            let app = NSApplication.shared
            if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
            let frame = CGRect(x: 0, y: 0, width: 1160, height: 738)
            let root = page.padding(.horizontal, 22).padding(.top, 12)
                .frame(width: frame.width, height: frame.height).background(DashboardTheme.background(.apps))
            let host = NSHostingView(rootView: root.environment(\.locale, Locale(identifier: "zh_CN")).preferredColorScheme(.dark))
            let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: .darkAqua); window.contentView = host
            defer { window.contentView = nil }
            host.frame = frame; host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(180))
            let deadline = ContinuousClock.now + .seconds(15)
            while (tools.knownToolsBusy || model.batchBusy) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            host.layoutSubtreeIfNeeded(); window.displayIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: path))
            #expect(!window.isVisible)
        }
    }
}
