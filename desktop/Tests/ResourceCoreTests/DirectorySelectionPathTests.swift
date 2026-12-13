import Foundation
@testable import ResourceCore

private enum SelectionPathFailure: Error { case mismatch(String) }

/// Validate the exact argv passed to analyze, not a parallel path-normalization model.
func checkDirectorySelectionPath(in working: URL) throws {
    func argument(_ url: URL) throws -> String {
        let cmd = try ReadRequest.selectedDirectory(url).invocation
        guard cmd.file == "bin/analyze-go", cmd.arguments.count == 3,
              Array(cmd.arguments.prefix(2)) == ["--json", "--"] else { throw SelectionPathFailure.mismatch("argv shape") }
        return cmd.arguments[2]
    }
    func expectPath(_ url: URL, _ expected: String) throws {
        let actual = try argument(url)
        guard actual.utf8.elementsEqual(expected.utf8) else {
            throw SelectionPathFailure.mismatch("\(url.absoluteString): actual=\(Array(actual.utf8.suffix(12))) expected=\(Array(expected.utf8.suffix(12)))")
        }
    }
    func reject(_ url: URL) throws {
        do { _ = try argument(url) }
        catch CLIError.invalidDirectory { return }
        throw SelectionPathFailure.mismatch("unexpectedly accepted: \(url)")
    }
    let fm = FileManager.default
    let root = working.appendingPathComponent("selection-path-\(UUID())", isDirectory: true)
    let actual = root.appendingPathComponent("actual/nested", isDirectory: true)
    let alias = root.appendingPathComponent("alias", isDirectory: true)
    try fm.createDirectory(at: actual, withIntermediateDirectories: true)
    try fm.createSymbolicLink(atPath: alias.path, withDestinationPath: actual.path)
    let rootURL = root.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    try expectPath(URL(string: rootURL + "//./alias///")!, alias.path)
    try expectPath(actual, actual.path)
    try reject(URL(string: rootURL + "/alias/../sibling")!)
    try reject(URL(string: rootURL + "/alias/%2E%2E/sibling")!)
    try expectPath(URL(string: "file://localhost/")!, "/")
    for name in ["Case", "case", "name; $HOME #1", "literal%2F"] {
        try expectPath(root.appendingPathComponent(name), root.path + "/" + name)
    }
    // Use wire bytes as the oracle; Swift String equality treats these two as equivalent.
    for (wire, suffix): (String, [UInt8]) in [("%C3%A9", [195, 169]), ("e%CC%81", [101, 204, 129])] {
        let value = try argument(URL(string: rootURL + "/" + wire)!)
        guard Array(value.utf8) == Array(root.path.utf8) + [47] + suffix else {
            throw SelectionPathFailure.mismatch("changed Unicode spelling: \(wire)")
        }
    }
    for url in ["https://example.invalid/path", "file://example.invalid/dir", "file:///dir%2Fmore",
                "file:///bad%00path", "file:///tmp?a", "file:///tmp#part"] {
        try reject(URL(string: url)!)
    }
    try reject(URL(string: "relative", relativeTo: root)!)
}

#if !MOLE_MEMORY_CHECK
import Testing
@Test func directorySelectionKeepsOnlyUnambiguousLocalSpellings() throws {
    let working = FileManager.default.temporaryDirectory.appendingPathComponent("selected-dir-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: working, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: working) }
    try checkDirectorySelectionPath(in: working)
}
#endif
