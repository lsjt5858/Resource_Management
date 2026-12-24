import Foundation
@testable import ResourceCore

// F183 · applications 通道在合成 HOME 下漏扫每用户发现根的回归。只读发现根只注入
// applications 请求；status / directory 请求不携带；不存在的根不注入。全部使用
// 合成夹具 HOME，不读取宿主目录。

func checkApplicationsDiscoveryRoots(in working: URL) throws {
    enum Failure: Error { case wrongEnvironment }
    let home = working.appendingPathComponent("discovery-environment-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
    let roots = [
        ("MOLE_UNINSTALL_USER_APPS_DIR", "Applications"),
        ("MOLE_UNINSTALL_USER_INPUT_METHODS_DIR", "Library/Input Methods"),
        ("MOLE_UNINSTALL_PLAYCOVER_APPS_DIR", "Library/Containers/io.playcover.PlayCover/Applications"),
    ]
    guard ReadOnlyCLI.applicationDiscoveryEnvironment(home: home).isEmpty else { throw Failure.wrongEnvironment }
    for (_, path) in roots {
        try FileManager.default.createDirectory(at: home.appendingPathComponent(path), withIntermediateDirectories: true)
    }
    let expected = roots.map { "\($0.0)=\(home.path)/\($0.1)" }
    let app = ReadOnlyCLI.childEnvironment(for: .applications, home: home)
    guard ReadOnlyCLI.applicationDiscoveryEnvironment(home: home) == expected,
          expected.allSatisfy(app.contains) else { throw Failure.wrongEnvironment }
    for request in [ReadRequest.status, .directory(home)] {
        let env = ReadOnlyCLI.childEnvironment(for: request, home: home)
        guard !roots.contains(where: { root in env.contains { $0.hasPrefix(root.0 + "=") } }),
              env.contains("MO_NO_OPLOG=1"), env.contains("MOLE_TEST_NO_AUTH=1") else { throw Failure.wrongEnvironment }
    }
}

#if !MOLE_MEMORY_CHECK
import Testing

@Suite struct UninstallDiscoveryRootsF183Tests {

    private static let playcoverComponent = "Library/Containers/io.playcover.PlayCover/Applications"

    private static func fixtureHome(withRoots: Bool) throws -> URL {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("f183-home-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: false)
        if withRoots {
            try fm.createDirectory(at: home.appendingPathComponent("Applications", isDirectory: true), withIntermediateDirectories: true)
            try fm.createDirectory(at: home.appendingPathComponent("Library/Input Methods", isDirectory: true), withIntermediateDirectories: true)
            try fm.createDirectory(at: home.appendingPathComponent(playcoverComponent, isDirectory: true), withIntermediateDirectories: true)
        }
        return home
    }

    @Test func applicationsChannelInjectsExistingPerUserRoots() throws {
        let home = try Self.fixtureHome(withRoots: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let env = ReadOnlyCLI.applicationDiscoveryEnvironment(home: home)
        #expect(env == [
            "MOLE_UNINSTALL_USER_APPS_DIR=\(home.path)/Applications",
            "MOLE_UNINSTALL_USER_INPUT_METHODS_DIR=\(home.path)/Library/Input Methods",
            "MOLE_UNINSTALL_PLAYCOVER_APPS_DIR=\(home.path)/\(Self.playcoverComponent)",
        ])
    }

    @Test func missingRootsAreNotInjected() throws {
        let home = try Self.fixtureHome(withRoots: false)
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(ReadOnlyCLI.applicationDiscoveryEnvironment(home: home).isEmpty)
    }

    @Test func onlyApplicationsRequestCarriesDiscoveryRoots() throws {
        let home = try Self.fixtureHome(withRoots: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let appsEnv = ReadOnlyCLI.childEnvironment(for: .applications, home: home)
        let statusEnv = ReadOnlyCLI.childEnvironment(for: .status, home: home)
        let directoryEnv = ReadOnlyCLI.childEnvironment(for: .directory(home), home: home)
        #expect(appsEnv.contains("MOLE_UNINSTALL_USER_APPS_DIR=\(home.path)/Applications"))
        #expect(appsEnv.contains("MOLE_UNINSTALL_USER_INPUT_METHODS_DIR=\(home.path)/Library/Input Methods"))
        #expect(appsEnv.contains("MOLE_UNINSTALL_PLAYCOVER_APPS_DIR=\(home.path)/\(Self.playcoverComponent)"))
        #expect(appsEnv.contains("_MOLE_UNINSTALL_LIST_CACHE_DIR=\(home.path)/Library/Caches/ResourceManagement/cli-uninstall-list-v1"))
        for env in [statusEnv, directoryEnv] {
            #expect(!env.contains { $0.hasPrefix("MOLE_UNINSTALL_USER_APPS_DIR=") })
            #expect(!env.contains { $0.hasPrefix("MOLE_UNINSTALL_USER_INPUT_METHODS_DIR=") })
            #expect(!env.contains { $0.hasPrefix("MOLE_UNINSTALL_PLAYCOVER_APPS_DIR=") })
            #expect(!env.contains { $0.hasPrefix("_MOLE_UNINSTALL_LIST_CACHE_DIR=") })
            #expect(env.contains("MO_NO_OPLOG=1"))
            #expect(env.contains("MOLE_TEST_NO_AUTH=1"))
        }
    }

    @Test func applicationListCachePersistsWhileWorkerHomesStayPrivate() async throws {
        let home = try Self.fixtureHome(withRoots: false)
        defer { try? FileManager.default.removeItem(at: home) }
        let environment = ReadOnlyCLI.childEnvironment(for: .applications, home: home)
        let script = """
        case "$HOME" in */resource-management-*/home) ;; *) exit 90 ;; esac
        test "$HOME" != "$1" || exit 91
        mkdir -p "$_MOLE_UNINSTALL_LIST_CACHE_DIR" || exit 92
        printf '%s\\n' "$HOME" >> "$_MOLE_UNINSTALL_LIST_CACHE_DIR/workers"
        cat "$_MOLE_UNINSTALL_LIST_CACHE_DIR/workers"
        """
        let first = try await BoundedReadCommand.run(
            URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script, "cache-test", home.path],
            timeout: 2, environment: environment
        )
        let second = try await BoundedReadCommand.run(
            URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script, "cache-test", home.path],
            timeout: 2, environment: environment
        )
        #expect(first.status == 0 && second.status == 0)
        let workers = String(decoding: second.stdout, as: UTF8.self).split(separator: "\n")
        #expect(workers.count == 2 && Set(workers).count == 2)
        #expect(second.stdout.starts(with: first.stdout))
    }
}
#endif
