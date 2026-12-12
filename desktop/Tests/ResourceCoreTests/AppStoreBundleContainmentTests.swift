import Darwin
import Foundation
@testable import ResourceCore

#if !MOLE_MEMORY_CHECK
import Testing
@Test func updateBundleUsesOnlyRealPackageDirectories() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("app-containment-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    try checkAppStoreBundleContainment(in: root)
}
#endif

func checkAppStoreBundleContainment(in root: URL) throws {
    enum Failure: Error { case normalApp, linkedContents, linkedReceiptDirectory, linkedLeaf, oversizedPlist, fixture }
    let fm = FileManager.default
    let base = root.appendingPathComponent("BundleContainment", isDirectory: true)
    let normal = base.appendingPathComponent("Normal.app", isDirectory: true)
    let contents = normal.appendingPathComponent("Contents", isDirectory: true)
    let receipt = contents.appendingPathComponent("_MASReceipt", isDirectory: true)
    try fm.createDirectory(at: receipt, withIntermediateDirectories: true)
    let info = try PropertyListSerialization.data(fromPropertyList: [
        "CFBundleIdentifier": "example.isolated.app", "CFBundleShortVersionString": "2.3"
    ], format: .binary, options: 0)
    try info.write(to: contents.appendingPathComponent("Info.plist"), options: .withoutOverwriting)
    let receiptFile = receipt.appendingPathComponent("receipt")
    // Presence is enough; no payload or read is required, and a FIFO is never a receipt.
    try Data().write(to: receiptFile, options: .withoutOverwriting)
    guard case .success(let app) = AppStoreUpdateBundleReader.read(at: normal),
          app.bundleID == "example.isolated.app", app.marketingVersion == "2.3", app.masReceiptPresent
    else { throw Failure.normalApp }

    let linkedContents = base.appendingPathComponent("LinkedContents.app", isDirectory: true)
    try fm.createDirectory(at: linkedContents, withIntermediateDirectories: false)
    try fm.createSymbolicLink(at: linkedContents.appendingPathComponent("Contents"), withDestinationURL: contents)
    guard case .failure(.invalidBundle) = AppStoreUpdateBundleReader.read(at: linkedContents) else { throw Failure.linkedContents }

    func makeContents(_ name: String) throws -> (URL, URL) {
        let bundle = base.appendingPathComponent(name, isDirectory: true)
        let folder = bundle.appendingPathComponent("Contents", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return (bundle, folder)
    }
    let (linkApp, linkFolder) = try makeContents("LinkedReceipt.app")
    try info.write(to: linkFolder.appendingPathComponent("Info.plist"), options: .withoutOverwriting)
    try fm.createSymbolicLink(at: linkFolder.appendingPathComponent("_MASReceipt"), withDestinationURL: receipt)
    guard case .success(let linkRecord) = AppStoreUpdateBundleReader.read(at: linkApp),
          !linkRecord.masReceiptPresent else { throw Failure.linkedReceiptDirectory }

    let fifoApp = base.appendingPathComponent("FIFOReceipt.app", isDirectory: true)
    let fifoContents = fifoApp.appendingPathComponent("Contents", isDirectory: true)
    let fifoFolder = fifoContents.appendingPathComponent("_MASReceipt", isDirectory: true)
    try fm.createDirectory(at: fifoFolder, withIntermediateDirectories: true)
    try info.write(to: fifoContents.appendingPathComponent("Info.plist"), options: .withoutOverwriting)
    guard mkfifo(fifoFolder.appendingPathComponent("receipt").path, 0o600) == 0 else { throw Failure.fixture }
    guard case .success(let fifoRecord) = AppStoreUpdateBundleReader.read(at: fifoApp),
          !fifoRecord.masReceiptPresent else { throw Failure.linkedLeaf }

    let (overApp, overFolder) = try makeContents("Oversized.app")
    try Data(repeating: 1, count: 256 * 1024 + 1).write(to: overFolder.appendingPathComponent("Info.plist"), options: .withoutOverwriting)
    guard case .failure(.invalidBundle) = AppStoreUpdateBundleReader.read(at: overApp) else { throw Failure.oversizedPlist }
}
