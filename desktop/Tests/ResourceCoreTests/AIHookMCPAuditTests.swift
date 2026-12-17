import Foundation
import Testing
@testable import ResourceCore

@Suite struct AIHookMCPAuditTests {
    private let fm = FileManager.default

    @Test func hooksAndMCPServersReportOnlyMissingPaths() throws {
        try withFixture { root in
            let existing = root.appendingPathComponent("scripts/existing.sh")
            try writeScript(existing)
            let existingMCPURL = root.appendingPathComponent("scripts/existing-mcp")
            try writeScript(existingMCPURL)
            let existingMCP = existingMCPURL.path
            let missingHook = root.appendingPathComponent("scripts/missing-hook.sh").path
            let missingMCP = root.appendingPathComponent("scripts/missing-mcp").path

            let settings: [String: Any] = [
                "hooks": [
                    "PreToolUse": [
                        [
                            "matcher": "Bash",
                            "hooks": [
                                hook("\(existing.path) --check"),
                                hook("\(missingHook) --run")
                            ]
                        ] as [String: Any]
                    ]
                ] as [String: Any]
            ]
            try writeJSON(settings, to: root.appendingPathComponent(".claude/settings.json"))

            let localSettings: [String: Any] = [
                "mcpServers": [
                    "live": server(existingMCP),
                    "broken": server(missingMCP, args: ["--flag"], env: ["KEY": "SECRET_TOKEN_XYZ"])
                ] as [String: Any]
            ]
            try writeJSON(localSettings, to: root.appendingPathComponent(".claude/settings.local.json"))

            let report = AIHookMCPAudit.audit(root: root)
            #expect(report.configsChecked == [".claude/settings.json", ".claude/settings.local.json"])
            #expect(report.unreadable.isEmpty)
            #expect(report.skippedCommands == 0)
            #expect(report.findings == [
                .init(
                    id: ".claude/settings.json|Hook|PreToolUse|1",
                    tool: "Claude Code",
                    configPath: ".claude/settings.json",
                    kind: .hook,
                    entry: "PreToolUse",
                    command: missingHook
                ),
                .init(
                    id: ".claude/settings.local.json|MCP|broken|1",
                    tool: "Claude Code",
                    configPath: ".claude/settings.local.json",
                    kind: .mcp,
                    entry: "broken",
                    command: missingMCP
                )
            ])
        }
    }

    @Test func tildeExpandsAgainstProvidedRootInsteadOfHostHome() throws {
        try withFixture { root in
            try writeScript(root.appendingPathComponent("scripts/present.sh"))
            let missing = "~/scripts/absent.sh"
            let settings: [String: Any] = [
                "hooks": [
                    "PostToolUse": [
                        [
                            "hooks": [
                                hook("~/scripts/present.sh"),
                                hook("\(missing) --check")
                            ]
                        ] as [String: Any]
                    ]
                ] as [String: Any]
            ]
            try writeJSON(settings, to: root.appendingPathComponent(".claude/settings.json"))

            let report = AIHookMCPAudit.audit(root: root)
            #expect(report.findings.count == 1)
            #expect(report.findings.first?.command == missing)
            #expect(report.findings.first?.entry == "PostToolUse")
            #expect(report.findings.first?.kind == .hook)
            #expect(report.skippedCommands == 0)
        }
    }

    @Test func bareCommandsArgumentsAndQuotedPathsAreHandledConservatively() throws {
        try withFixture { root in
            let missing = root.appendingPathComponent("bin/missing-script.sh").path
            let missingSpaced = root.appendingPathComponent("bin/missing script.sh").path
            let existingSpaced = root.appendingPathComponent("bin/existing script.sh")
            try writeScript(existingSpaced)

            let settings: [String: Any] = [
                "hooks": [
                    "PreToolUse": [
                        [
                            "hooks": [
                                hook("npx some-hook"),
                                hook("node /tmp/server.js"),
                                hook(""),
                                hook("   "),
                                hook("python3 scripts/run.py")
                            ]
                        ] as [String: Any]
                    ],
                    "PostToolUse": [
                        [
                            "hooks": [
                                hook("\(missing) --flag --token SECRET_TOKEN_XYZ"),
                                hook("\"\(missingSpaced)\" --flag"),
                                hook("'\(missingSpaced)' --flag"),
                                hook("\"\(existingSpaced.path)\" --flag")
                            ]
                        ] as [String: Any]
                    ]
                ] as [String: Any],
                "mcpServers": [
                    "bare": server("npx", args: ["-y", "server"]),
                    "empty": server(""),
                    "quoted-missing": server("\"\(missingSpaced)\" --flag")
                ] as [String: Any]
            ]
            try writeJSON(settings, to: root.appendingPathComponent(".claude/settings.json"))

            let report = AIHookMCPAudit.audit(root: root)
            #expect(report.skippedCommands == 7)
            #expect(report.findings.map(\.command) == [missingSpaced, missing, missingSpaced])
            #expect(report.findings.map(\.kind) == [.hook, .hook, .mcp])
            #expect(report.findings.prefix(2).allSatisfy { $0.entry == "PostToolUse" })
            #expect(report.findings.last?.entry == "quoted-missing")
            #expect(report.findings.allSatisfy {
                !$0.command.contains("--flag") && !$0.command.contains("--token")
                    && !$0.command.contains("SECRET_TOKEN_XYZ")
            })
            #expect(report.findings.map(\.id) == [
                ".claude/settings.json|Hook|PostToolUse|1",
                ".claude/settings.json|Hook|PostToolUse|2",
                ".claude/settings.json|MCP|quoted-missing|1"
            ])
        }
    }

    @Test func corruptSymlinkOversizeAndNonRegularConfigsAreNotFollowedOrModified() throws {
        try withFixture { root in
            let claudeDir = root.appendingPathComponent(".claude")
            try fm.createDirectory(at: claudeDir, withIntermediateDirectories: true)
            let corrupt = claudeDir.appendingPathComponent("settings.json")
            let corruptData = Data("{broken SECRET_TOKEN_XYZ".utf8)
            try corruptData.write(to: corrupt)

            let externalDir = fm.temporaryDirectory.resolvingSymlinksInPath()
                .appendingPathComponent("AIHookMCPAuditExternal-\(UUID())", isDirectory: true)
            try fm.createDirectory(at: externalDir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: externalDir) }
            let externalConfig = externalDir.appendingPathComponent("config.json")
            let missing = root.appendingPathComponent("bin/from-external.sh").path
            let externalObject: [String: Any] = [
                "hooks": [
                    "PreToolUse": [
                        [
                            "hooks": [
                                hook(missing)
                            ]
                        ] as [String: Any]
                    ]
                ] as [String: Any]
            ]
            let externalData = try JSONSerialization.data(withJSONObject: externalObject)
            try externalData.write(to: externalConfig)

            let linked = claudeDir.appendingPathComponent("settings.local.json")
            try fm.createSymbolicLink(at: linked, withDestinationURL: externalConfig)

            let oversize = root.appendingPathComponent(".claude.json")
            let oversizeBase = String(data: externalData, encoding: .utf8) ?? "{}"
            let oversizeData = Data((oversizeBase + String(repeating: " ", count: 1024 * 1024 + 16)).utf8)
            try oversizeData.write(to: oversize)

            let nonRegular = root.appendingPathComponent(".cursor/mcp.json")
            try fm.createDirectory(at: nonRegular, withIntermediateDirectories: true)

            let report = AIHookMCPAudit.audit(root: root)
            #expect(report.findings.isEmpty)
            #expect(report.configsChecked.isEmpty)
            #expect(report.skippedCommands == 0)
            #expect(report.unreadable.count == 4)
            let joined = report.unreadable.joined(separator: "\n")
            #expect(joined.contains(".claude/settings.json"))
            #expect(joined.contains("JSON 无法解析"))
            #expect(joined.contains(".claude/settings.local.json"))
            #expect(joined.contains("符号链接"))
            #expect(joined.contains(".claude.json"))
            #expect(joined.contains("上限"))
            #expect(joined.contains(".cursor/mcp.json"))
            #expect(!joined.contains(".cursor/hooks.json"))
            #expect(!joined.contains("SECRET_TOKEN_XYZ"))

            #expect(try Data(contentsOf: corrupt) == corruptData)
            #expect(try Data(contentsOf: externalConfig) == externalData)
            #expect(try Data(contentsOf: oversize) == oversizeData)
            #expect(try fm.destinationOfSymbolicLink(atPath: linked.path) == externalConfig.path)
            var isDirectory: ObjCBool = false
            #expect(fm.fileExists(atPath: nonRegular.path, isDirectory: &isDirectory) && isDirectory.boolValue)
        }
    }

    @Test func reportOmitsArgumentsEnvironmentValuesAndSecrets() throws {
        try withFixture { root in
            let missing = root.appendingPathComponent("bin/missing").path
            let settings: [String: Any] = [
                "hooks": [
                    "PreToolUse": [
                        [
                            "hooks": [
                                hook("\(missing) --token SECRET_TOKEN_XYZ"),
                                hook("SECRET_ARG_XYZ=1 \(missing)")
                            ]
                        ] as [String: Any]
                    ]
                ] as [String: Any],
                "mcpServers": [
                    "secret-server": server(
                        missing,
                        args: ["--key", "SECRET_ARG_XYZ"],
                        env: ["API_KEY": "SECRET_TOKEN_XYZ"]
                    )
                ] as [String: Any]
            ]
            try writeJSON(settings, to: root.appendingPathComponent(".claude/settings.json"))
            try Data("{ SECRET_ARG_XYZ".utf8).write(to: root.appendingPathComponent(".claude.json"))

            let report = AIHookMCPAudit.audit(root: root)
            #expect(report.findings.count == 2)
            #expect(report.findings.allSatisfy { $0.command == missing })
            #expect(report.skippedCommands == 1)
            #expect(report.unreadable.count == 1)

            let texts = report.findings.flatMap {
                [$0.id, $0.tool, $0.configPath, $0.kind.rawValue, $0.entry, $0.command]
            } + report.configsChecked + report.unreadable
                + [String(describing: report), String(reflecting: report)]
            for text in texts {
                #expect(!text.contains("SECRET_TOKEN_XYZ"))
                #expect(!text.contains("SECRET_ARG_XYZ"))
                #expect(!text.contains("--token"))
                #expect(!text.contains("--key"))
            }
        }
    }

    @Test func nestedProjectsCursorHooksAndStableOrderingAreDeterministic() throws {
        try withFixture { root in
            let existing = root.appendingPathComponent("bin/existing.sh")
            try writeScript(existing)
            let path = { (name: String) in root.appendingPathComponent("bin/\(name)").path }
            let p1 = path("p1.sh"), p2 = path("p2.sh"), p3 = path("p3.sh")
            let p4 = path("p4.sh"), p5 = path("p5.sh"), p6 = path("p6.sh")
            let p7 = path("p7.sh"), p8 = path("p8.sh"), p9 = path("p9.sh"), p10 = path("p10.sh")

            let claudeJSON: [String: Any] = [
                "projects": [
                    "/example/project": [
                        "mcpServers": [
                            "nested": server(p2)
                        ] as [String: Any],
                        "hooks": [
                            "PostToolUse": [
                                ["command": p1]
                            ]
                        ] as [String: Any]
                    ] as [String: Any]
                ] as [String: Any]
            ]
            try writeJSON(claudeJSON, to: root.appendingPathComponent(".claude.json"))

            let settings: [String: Any] = [
                "hooks": [
                    "PreToolUse": [
                        [
                            "hooks": [
                                hook(p3),
                                hook(p3)
                            ]
                        ] as [String: Any]
                    ],
                    "PostToolUse": [
                        [
                            "hooks": [
                                hook(p5),
                                hook(p4)
                            ]
                        ] as [String: Any]
                    ],
                    "Notification": [
                        [
                            "hooks": [
                                hook(p6)
                            ]
                        ] as [String: Any]
                    ]
                ] as [String: Any],
                "mcpServers": [
                    "zeta": server(p7),
                    "alpha": server(p8)
                ] as [String: Any]
            ]
            try writeJSON(settings, to: root.appendingPathComponent(".claude/settings.json"))

            let cursorHooks: [String: Any] = [
                "version": 1,
                "hooks": [
                    "afterFileEdit": [
                        ["command": p9]
                    ]
                ] as [String: Any]
            ]
            try writeJSON(cursorHooks, to: root.appendingPathComponent(".cursor/hooks.json"))

            let cursorMCP: [String: Any] = [
                "mcpServers": [
                    "ok": server(existing.path),
                    "filesystem": server(p10)
                ] as [String: Any]
            ]
            try writeJSON(cursorMCP, to: root.appendingPathComponent(".cursor/mcp.json"))

            let report = AIHookMCPAudit.audit(root: root)
            #expect(report.configsChecked == [
                ".claude/settings.json",
                ".claude.json",
                ".cursor/mcp.json",
                ".cursor/hooks.json"
            ])
            #expect(report.unreadable.isEmpty)
            #expect(report.skippedCommands == 0)

            typealias Row = [String] // configPath, kind, entry, command, tool, id
            let actual: [Row] = report.findings.map {
                [$0.configPath, $0.kind.rawValue, $0.entry, $0.command, $0.tool, $0.id]
            }
            #expect(actual == [
                [".claude.json", "Hook", "PostToolUse", p1, "Claude Code", ".claude.json|Hook|PostToolUse|1"],
                [".claude.json", "MCP", "nested", p2, "Claude Code", ".claude.json|MCP|nested|1"],
                [".claude/settings.json", "Hook", "Notification", p6, "Claude Code", ".claude/settings.json|Hook|Notification|1"],
                [".claude/settings.json", "Hook", "PostToolUse", p4, "Claude Code", ".claude/settings.json|Hook|PostToolUse|1"],
                [".claude/settings.json", "Hook", "PostToolUse", p5, "Claude Code", ".claude/settings.json|Hook|PostToolUse|2"],
                [".claude/settings.json", "Hook", "PreToolUse", p3, "Claude Code", ".claude/settings.json|Hook|PreToolUse|1"],
                [".claude/settings.json", "MCP", "alpha", p8, "Claude Code", ".claude/settings.json|MCP|alpha|1"],
                [".claude/settings.json", "MCP", "zeta", p7, "Claude Code", ".claude/settings.json|MCP|zeta|1"],
                [".cursor/hooks.json", "Hook", "afterFileEdit", p9, "Cursor", ".cursor/hooks.json|Hook|afterFileEdit|1"],
                [".cursor/mcp.json", "MCP", "filesystem", p10, "Cursor", ".cursor/mcp.json|MCP|filesystem|1"]
            ])
            #expect(Set(report.findings.map(\.id)).count == report.findings.count)
            #expect(AIHookMCPAudit.audit(root: root) == report)

            let empty = AIHookMCPAudit.Report(findings: [], configsChecked: [], unreadable: [], skippedCommands: 0)
            #expect(AIHookMCPAudit.audit(root: root.appendingPathComponent("does-not-exist")) == empty)
            let blank = root.appendingPathComponent("blank")
            try fm.createDirectory(at: blank, withIntermediateDirectories: true)
            #expect(AIHookMCPAudit.audit(root: blank) == empty)
        }
    }

    @Test func directHookArraysAndUnnamedHooksUseFallbackEntry() throws {
        try withFixture { root in
            let missing = root.appendingPathComponent("bin/direct.sh").path
            let localSettings: [String: Any] = [
                "hooks": [
                    [
                        "hooks": [
                            hook(missing),
                            ["command": 42]
                        ]
                    ] as [String: Any]
                ]
            ]
            try writeJSON(localSettings, to: root.appendingPathComponent(".claude/settings.local.json"))

            let report = AIHookMCPAudit.audit(root: root)
            #expect(report.findings.map(\.entry) == ["hooks"])
            #expect(report.findings.map(\.command) == [missing])
            #expect(report.findings.first?.configPath == ".claude/settings.local.json")
            #expect(report.skippedCommands == 1)
        }
    }

    // MARK: - Fixture helpers

    private func withFixture(_ body: (URL) throws -> Void) throws {
        let root = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("AIHookMCPAudit-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try body(root)
    }

    private func writeScript(_ url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: url)
    }

    private func writeJSON(_ object: Any, to url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        try data.write(to: url)
    }

    private func hook(_ command: String) -> [String: Any] {
        ["type": "command", "command": command]
    }

    private func server(_ command: String, args: [String] = [], env: [String: String] = [:]) -> [String: Any] {
        var result: [String: Any] = ["command": command]
        if !args.isEmpty { result["args"] = args }
        if !env.isEmpty { result["env"] = env }
        return result
    }
}
