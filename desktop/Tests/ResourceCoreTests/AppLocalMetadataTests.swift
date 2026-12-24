import Foundation
import ResourceCore
import Testing

@Test func appLocalMetadataReadsVersionAndDatesFromFixtureBundle() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("app-meta-\(UUID().uuidString)")
    let app = root.appendingPathComponent("Sample.app")
    let contents = app.appendingPathComponent("Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let plist = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict><key>CFBundleShortVersionString</key><string> 2.4.1 </string></dict></plist>
    """
    try Data(plist.utf8).write(to: contents.appendingPathComponent("Info.plist"))
    let metadata = AppLocalMetadata.load(path: app.path)
    #expect(metadata.version == "2.4.1")
    #expect(metadata.installedAt != nil)
}

@Test func appLocalMetadataRelativeAndDateLabels() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(AppLocalMetadata.relativeLabel(nil, now: now) == nil)
    #expect(AppLocalMetadata.relativeLabel(now.addingTimeInterval(-10), now: now) == "刚刚")
    #expect(AppLocalMetadata.relativeLabel(now.addingTimeInterval(-180), now: now) == "3 分钟前")
    #expect(AppLocalMetadata.relativeLabel(now.addingTimeInterval(-7_200), now: now) == "2 小时前")
    #expect(AppLocalMetadata.relativeLabel(now.addingTimeInterval(-3 * 86_400), now: now) == "3 天前")
    #expect(AppLocalMetadata.relativeLabel(now.addingTimeInterval(-90 * 86_400), now: now) == "3 个月前")
    #expect(AppLocalMetadata.relativeLabel(now.addingTimeInterval(-400 * 86_400), now: now) == "1 年前")
    #expect(AppLocalMetadata.dateLabel(Date(timeIntervalSince1970: 0)) == "1970-01-01")
    #expect(AppLocalMetadata.dateLabel(nil) == nil)
}
