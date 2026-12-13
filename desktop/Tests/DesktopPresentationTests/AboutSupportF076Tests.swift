import Darwin
import Foundation
import Testing
@testable import ResourceManagement

@Suite struct AboutSupportF076Tests {
    @Test func desktopAndSourceVersionsRemainIndependent() throws {
        try withFixtureRoot { root in
            let script = root.appendingPathComponent("mole")
            try Data("""
            #!/bin/sh
            exit 97
            VERSION="8.14.2"
            """.utf8).write(to: script)

            let build = AboutBuildF076.read(
                preview: false,
                desktopInfo: { ["CFBundleShortVersionString": "0.9", "CFBundleVersion": "42"] },
                sourceRoot: { root }
            )
            #expect(build.desktopVersion == "0.9")
            #expect(build.desktopBuild == "42")
            #expect(build.sourceCLIVersion == "8.14.2")
        }
    }

    @Test func missingSourceDoesNotFallBackToAnInstalledOrSampleVersion() throws {
        try withFixtureRoot { root in
            // An unrelated `mo` file is not an eligible version source.
            try Data("VERSION=\"4.5.6\"".utf8).write(to: root.appendingPathComponent("mo"))
            let build = AboutBuildF076.read(
                preview: false,
                desktopInfo: { ["CFBundleShortVersionString": "  ", "CFBundleVersion": 42] },
                sourceRoot: { root }
            )
            #expect(build.desktopVersion == nil)
            #expect(build.desktopBuild == nil)
            #expect(build.sourceCLIVersion == nil)
        }
    }

    @Test(arguments: [
        "VERSION=\"$(printf 1.2.3)\"",
        "VERSION=\"1.2.3\"\nVERSION=\"2.3.4\"",
        "# VERSION=\"1.2.3\"",
        "VERSION=\"1.2.3\"; echo hello",
    ])
    func rejectsNonliteralOrAmbiguousVersionDeclarations(_ source: String) {
        #expect(SourceCLIVersionF076.parse(source) == nil)
    }

    @Test func refusesSymlinkFIFODirectoryAndOversizeSource() throws {
        try withFixtureRoot { root in
            let fm = FileManager.default
            let script = root.appendingPathComponent("mole")
            let alternate = root.appendingPathComponent("unrelated")
            try Data("VERSION=\"1.2.3\"".utf8).write(to: alternate)
            try fm.createSymbolicLink(at: script, withDestinationURL: alternate)
            #expect(SourceCLIVersionF076.read(in: root) == nil)
            try fm.removeItem(at: script)

            try #require(mkfifo(script.path, 0o600) == 0)
            #expect(SourceCLIVersionF076.read(in: root) == nil)
            try fm.removeItem(at: script)

            try fm.createDirectory(at: script, withIntermediateDirectories: false)
            #expect(SourceCLIVersionF076.read(in: root) == nil)
            try fm.removeItem(at: script)

            let large = "VERSION=\"1.2.3\"\n" + String(repeating: "#\n", count: 64 * 1024)
            try Data(large.utf8).write(to: script)
            #expect(SourceCLIVersionF076.read(in: root) == nil)
        }
    }

    @Test func previewDoesNotReadBundleMetadataOrLocateTheSourceCheckout() {
        let build = AboutBuildF076.read(
            preview: true,
            desktopInfo: {
                Issue.record("Preview must not read the running build")
                return [:]
            },
            sourceRoot: {
                Issue.record("Preview must not locate the project")
                return nil
            }
        )
        #expect(build.desktopVersion == "0.1.0")
        #expect(build.desktopBuild == "1")
        #expect(build.sourceCLIVersion == "1.2.3")
    }

    @Test func supportUsesOnlyFixedRepositoryDestinations() {
        #expect(AboutSupportLinkF076.allCases.map(\.url.absoluteString) == [
            "https://github.com/lsjt5858/Resource_Management/blob/main/README.md",
            "https://github.com/tw93/Mole/releases",
            "https://github.com/lsjt5858/Resource_Management/issues",
            "https://github.com/lsjt5858/Resource_Management/blob/main/LICENSE",
        ])
    }

    private func withFixtureRoot(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AboutSupportF076-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root)
    }
}
