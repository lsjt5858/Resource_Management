import Darwin
import Foundation
import Testing
@testable import ResourceCore

private func makeModelsRoot(_ label: String) throws -> URL {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

private func writeFixture(_ data: Data, to url: URL) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try data.write(to: url)
}

private func setExactModification(_ seconds: Int, at url: URL) throws {
    var times = [
        timespec(tv_sec: seconds, tv_nsec: 0),
        timespec(tv_sec: seconds, tv_nsec: 0)
    ]
    let result = utimensat(AT_FDCWD, url.path, &times, 0)
    #expect(result == 0)
}

private func manifestData(layers: [String], config: String? = nil) -> Data {
    let layerJSON = layers.map { "{\"digest\":\"\($0)\"}" }.joined(separator: ",")
    let configJSON = config.map { ",\"config\":{\"digest\":\"\($0)\"}" } ?? ""
    return Data("{\"schemaVersion\":2,\"layers\":[\(layerJSON)]\(configJSON)}".utf8)
}

@Test func ollamaAuditDeduplicatesBlobsAndBuildsNames() throws {
    let fm = FileManager.default
    let root = try makeModelsRoot("ollama-audit")
    defer { try? fm.removeItem(at: root) }
    let blobs = root.appendingPathComponent("blobs", isDirectory: true)
    let manifests = root.appendingPathComponent("manifests", isDirectory: true)
    try fm.createDirectory(at: blobs, withIntermediateDirectories: true)

    let h1 = String(repeating: "a", count: 64)
    let h2 = String(repeating: "b", count: 64)
    let h3 = String(repeating: "c", count: 64)
    let h4 = String(repeating: "d", count: 64)
    try writeFixture(Data(repeating: 1, count: 128), to: blobs.appendingPathComponent("sha256-\(h1)"))
    try writeFixture(Data(repeating: 2, count: 64), to: blobs.appendingPathComponent("sha256-\(h2)"))
    try writeFixture(Data(repeating: 3, count: 32), to: blobs.appendingPathComponent("sha256-\(h3)"))
    try writeFixture(Data(repeating: 4, count: 48), to: blobs.appendingPathComponent("sha256-\(h4)"))

    let llama = manifests.appendingPathComponent("registry.ollama.ai/library/llama3/latest")
    try writeFixture(
        manifestData(
            layers: ["sha256:\(h1)", "sha256-\(h2)", "sha256:\(h1)"],
            config: "sha256:\(h3)"
        ),
        to: llama
    )
    let qwen = manifests.appendingPathComponent("registry.ollama.ai/library/qwen2/latest")
    try writeFixture(
        manifestData(
            layers: ["sha256:\(h1)", "sha256:\(h4)"],
            config: "sha256:\(h3)"
        ),
        to: qwen
    )
    let namespaced = manifests.appendingPathComponent("example.com/team/my-model/q4")
    try writeFixture(manifestData(layers: ["sha256:\(h4)"]), to: namespaced)

    let report = OllamaModelAudit.scan(root: root)
    #expect(report.incomplete.isEmpty)
    #expect(report.models.count == 3)
    let byID = Dictionary(uniqueKeysWithValues: report.models.map { ($0.id, $0) })

    let llamaModel = try #require(byID["registry.ollama.ai/library/llama3/latest"])
    #expect(llamaModel.name == "llama3:latest")
    #expect(llamaModel.logicalBytes == 224)
    #expect(llamaModel.missingBlobs == 0)
    #expect(!llamaModel.isPartial)
    #expect(llamaModel.manifestModified != nil)

    let qwenModel = try #require(byID["registry.ollama.ai/library/qwen2/latest"])
    #expect(qwenModel.name == "qwen2:latest")
    #expect(qwenModel.logicalBytes == 208)
    #expect(qwenModel.missingBlobs == 0)
    #expect(!qwenModel.isPartial)

    let namespacedModel = try #require(byID["example.com/team/my-model/q4"])
    #expect(namespacedModel.name == "example.com/team/my-model:q4")
    #expect(namespacedModel.logicalBytes == 48)
    #expect(namespacedModel.missingBlobs == 0)
}

@Test func ollamaAuditReportsMissingBlobsPartialAndSkipsUnsafeOrBrokenManifests() throws {
    let fm = FileManager.default
    let root = try makeModelsRoot("ollama-partial")
    defer { try? fm.removeItem(at: root) }
    let blobs = root.appendingPathComponent("blobs", isDirectory: true)
    let manifests = root.appendingPathComponent("manifests", isDirectory: true)
    let outside = root.appendingPathComponent("outside", isDirectory: true)
    try fm.createDirectory(at: blobs, withIntermediateDirectories: true)

    let h1 = String(repeating: "1", count: 64)
    let h2 = String(repeating: "2", count: 64)
    let h3 = String(repeating: "3", count: 64)
    try writeFixture(Data(repeating: 1, count: 50), to: blobs.appendingPathComponent("sha256-\(h1)"))
    try writeFixture(Data(repeating: 9, count: 900), to: outside.appendingPathComponent("blob-payload"))
    try fm.createSymbolicLink(
        at: blobs.appendingPathComponent("sha256-\(h3)"),
        withDestinationURL: outside.appendingPathComponent("blob-payload")
    )

    let partial = manifests.appendingPathComponent("registry.ollama.ai/library/partial/latest")
    try writeFixture(manifestData(layers: ["sha256:\(h1)", "sha256:\(h2)"]), to: partial)
    let linked = manifests.appendingPathComponent("registry.ollama.ai/library/linked/latest")
    try writeFixture(manifestData(layers: ["sha256:\(h1)", "sha256:\(h3)"]), to: linked)

    let broken = manifests.appendingPathComponent("registry.ollama.ai/library/broken/latest")
    try writeFixture(Data("{not-json".utf8), to: broken)
    let huge = manifests.appendingPathComponent("registry.ollama.ai/library/huge/latest")
    try writeFixture(Data(repeating: 0x20, count: 1024 * 1024 + 10), to: huge)

    let outsideManifest = outside.appendingPathComponent("evil-manifest.json")
    try writeFixture(manifestData(layers: ["sha256:\(h1)"]), to: outsideManifest)
    let evil = manifests.appendingPathComponent("registry.ollama.ai/library/evil/latest")
    try fm.createDirectory(at: evil.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.createSymbolicLink(atPath: evil.path, withDestinationPath: outsideManifest.path)

    let outsideLinkDir = outside.appendingPathComponent("linkdir", isDirectory: true)
    try writeFixture(
        manifestData(layers: ["sha256:\(h1)"]),
        to: outsideLinkDir.appendingPathComponent("latest")
    )
    try fm.createSymbolicLink(
        at: manifests.appendingPathComponent("registry.ollama.ai/library/linkdir"),
        withDestinationURL: outsideLinkDir
    )

    let report = OllamaModelAudit.scan(root: root)
    #expect(report.models.count == 2)
    let byID = Dictionary(uniqueKeysWithValues: report.models.map { ($0.id, $0) })

    let partialModel = try #require(byID["registry.ollama.ai/library/partial/latest"])
    #expect(partialModel.name == "partial:latest")
    #expect(partialModel.logicalBytes == 50)
    #expect(partialModel.missingBlobs == 1)
    #expect(partialModel.isPartial)

    let linkedModel = try #require(byID["registry.ollama.ai/library/linked/latest"])
    #expect(linkedModel.name == "linked:latest")
    #expect(linkedModel.logicalBytes == 50)
    #expect(linkedModel.missingBlobs == 1)
    #expect(linkedModel.isPartial)

    #expect(!report.models.contains { $0.id.contains("broken") })
    #expect(!report.models.contains { $0.id.contains("huge") })
    #expect(!report.models.contains { $0.id.contains("evil") })
    #expect(!report.models.contains { $0.id.contains("linkdir") })
    #expect(report.incomplete.contains { $0.contains("broken/latest") })
    #expect(report.incomplete.contains { $0.contains("huge/latest") && $0.contains("1 MB") })
    #expect(report.incomplete.contains { $0.contains("evil/latest") })
    #expect(report.incomplete.contains { $0.contains("linkdir") })
    #expect(try Data(contentsOf: outside.appendingPathComponent("blob-payload")).count == 900)
}

@Test func ollamaAuditWithoutBlobsDirectoryReportsLowerBoundZero() throws {
    let fm = FileManager.default
    let root = try makeModelsRoot("ollama-no-blobs")
    defer { try? fm.removeItem(at: root) }
    let h = String(repeating: "a", count: 64)
    let manifest = root.appendingPathComponent("manifests/registry.ollama.ai/library/solo/latest")
    try writeFixture(manifestData(layers: ["sha256:\(h)"]), to: manifest)

    let report = OllamaModelAudit.scan(root: root)
    #expect(report.models.count == 1)
    let model = try #require(report.models.first)
    #expect(model.name == "solo:latest")
    #expect(model.logicalBytes == 0)
    #expect(model.missingBlobs == 1)
    #expect(model.isPartial)
    #expect(report.incomplete.contains { $0.contains("blobs") })
}

@Test func ollamaCandidatesUseManifestAgeBoundaryAndIgnoreMissingDates() throws {
    let fm = FileManager.default
    let root = try makeModelsRoot("ollama-candidates")
    defer { try? fm.removeItem(at: root) }
    let blobs = root.appendingPathComponent("blobs", isDirectory: true)
    try fm.createDirectory(at: blobs, withIntermediateDirectories: true)
    let h = String(repeating: "e", count: 64)
    let blobURL = blobs.appendingPathComponent("sha256-\(h)")
    let blobPayload = Data(repeating: 7, count: 17)
    try writeFixture(blobPayload, to: blobURL)

    let base = 1_800_000_000
    let day = 86_400
    let now = Date(timeIntervalSince1970: Double(base))
    let entries: [(name: String, seconds: Int)] = [
        ("boundary", base - 90 * day),
        ("older", base - 91 * day),
        ("fresh", base - 90 * day + 1),
        ("fresh2", base - 30 * day)
    ]
    var boundaryURL = root.appendingPathComponent("manifests/registry.ollama.ai/library/boundary/latest")
    for entry in entries {
        let url = root.appendingPathComponent("manifests/registry.ollama.ai/library/\(entry.name)/latest")
        try writeFixture(manifestData(layers: ["sha256:\(h)"]), to: url)
        try setExactModification(entry.seconds, at: url)
        if entry.name == "boundary" { boundaryURL = url }
    }
    let beforeManifest = try Data(contentsOf: boundaryURL)

    let report = OllamaModelAudit.scan(root: root)
    #expect(report.incomplete.isEmpty)
    #expect(report.models.count == 4)
    let byID = Dictionary(uniqueKeysWithValues: report.models.map { ($0.id, $0) })
    #expect(byID["registry.ollama.ai/library/boundary/latest"]?.manifestModified
        == Date(timeIntervalSince1970: Double(base - 90 * day)))
    #expect(byID["registry.ollama.ai/library/older/latest"]?.manifestModified
        == Date(timeIntervalSince1970: Double(base - 91 * day)))

    let candidates = OllamaModelAudit.candidates(report, olderThanDays: 90, now: now)
    #expect(candidates.map(\.name) == ["boundary:latest", "older:latest"])
    #expect(!candidates.contains { $0.name == "fresh:latest" })
    #expect(!candidates.contains { $0.name == "fresh2:latest" })

    let thirtyDay = OllamaModelAudit.candidates(report, olderThanDays: 30, now: now)
    #expect(thirtyDay.map(\.name) == ["fresh2:latest", "fresh:latest", "boundary:latest", "older:latest"])

    let zeroDay = OllamaModelAudit.candidates(report, olderThanDays: 0, now: now)
    #expect(zeroDay.count == 4)
    let negativeDay = OllamaModelAudit.candidates(report, olderThanDays: -5, now: now)
    #expect(negativeDay.map(\.id) == zeroDay.map(\.id))

    let handBuilt = OllamaModelAudit.Report(
        models: [
            .init(
                id: "nil-mtime",
                name: "nil-mtime:latest",
                manifestModified: nil,
                logicalBytes: 12,
                missingBlobs: 0,
                isPartial: false
            ),
            .init(
                id: "future",
                name: "future:latest",
                manifestModified: now.addingTimeInterval(86_400),
                logicalBytes: 12,
                missingBlobs: 0,
                isPartial: false
            ),
            .init(
                id: "old",
                name: "old:latest",
                manifestModified: now.addingTimeInterval(-1),
                logicalBytes: 12,
                missingBlobs: 0,
                isPartial: false
            )
        ],
        incomplete: []
    )
    #expect(OllamaModelAudit.candidates(handBuilt, olderThanDays: 0, now: now).map(\.id) == ["old"])
    #expect(OllamaModelAudit.candidates(handBuilt, olderThanDays: 90, now: now).isEmpty)

    #expect(OllamaModelAudit.scan(root: root) == report)
    #expect(try Data(contentsOf: boundaryURL) == beforeManifest)
    #expect(try Data(contentsOf: blobURL) == blobPayload)
}

@Test func ollamaAuditHandlesEmptyRootsLimitAndDeadline() throws {
    let fm = FileManager.default
    let root = try makeModelsRoot("ollama-empty")
    defer { try? fm.removeItem(at: root) }

    let empty = OllamaModelAudit.scan(root: root)
    #expect(empty.models.isEmpty)
    #expect(empty.incomplete.isEmpty)

    let absent = OllamaModelAudit.scan(root: root.appendingPathComponent("missing-models", isDirectory: true))
    #expect(absent.models.isEmpty)
    #expect(absent.incomplete.isEmpty)

    let blobs = root.appendingPathComponent("blobs", isDirectory: true)
    try fm.createDirectory(at: blobs, withIntermediateDirectories: true)
    let h = String(repeating: "f", count: 64)
    try writeFixture(Data(repeating: 1, count: 11), to: blobs.appendingPathComponent("sha256-\(h)"))
    let base = 1_800_000_000
    for name in ["a", "b", "c"] {
        let url = root.appendingPathComponent("manifests/registry.ollama.ai/library/\(name)/latest")
        try writeFixture(manifestData(layers: ["sha256:\(h)"]), to: url)
        try setExactModification(base, at: url)
    }

    let limited = OllamaModelAudit.scan(root: root, limit: 2)
    #expect(limited.models.map(\.name) == ["a:latest", "b:latest"])
    #expect(limited.incomplete.contains { $0.contains("上限") })

    let zero = OllamaModelAudit.scan(root: root, limit: 0)
    #expect(zero.models.isEmpty)

    let expired = OllamaModelAudit.scan(root: root, deadlineSeconds: 0)
    #expect(expired.models.isEmpty)
    #expect(expired.incomplete.contains("读取超时"))
}
