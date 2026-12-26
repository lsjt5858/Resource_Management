import Foundation
import ResourceCore

/// CLI variants in the reference: only an installation proved to belong to the matching manager can be upgraded.
struct ManagedCLITool: Equatable, Sendable {
    enum Kind: String, Sendable { case npmCodex, brewCodex, android }
    let kind: Kind
    let prefix, local: String
    var name: String { kind == .android ? "android-platform-tools" : "Codex" }
    var executable: String { prefix + (kind == .npmCodex ? "/bin/npm" : "/bin/brew") }
    func arguments(version: String) -> [String]? {
        guard DotVersion.compare(version, local) == .orderedDescending else { return nil }
        switch kind {
        case .npmCodex: return ["install", "--global", "--prefix", prefix, "--ignore-scripts", "--registry=https://registry.npmjs.org", "@openai/codex@" + version]
        case .brewCodex: return ["upgrade", "--cask", "codex"]
        case .android: return ["upgrade", "--cask", "android-platform-tools"]
        }
    }

    static func installed(prefixes: [String] = ["/opt/homebrew", "/usr/local"]) -> [Self] {
        let fm = FileManager.default
        var found: [Self] = []
        for prefix in prefixes {
            let codex = URL(fileURLWithPath: prefix + "/bin/codex").resolvingSymlinksInPath().path
            let root = prefix + "/lib/node_modules/@openai/codex"
            if !found.contains(where: { $0.name == "Codex" }), codex == root + "/bin/codex.js",
               fm.isExecutableFile(atPath: prefix + "/bin/npm"),
               let obj = json(at: root + "/package.json"), obj["name"] as? String == "@openai/codex",
               let version = obj["version"] as? String, DotVersion.compare(version, "0") != nil {
                found.append(Self(kind: .npmCodex, prefix: prefix, local: version))
            }
            for (token, bin, kind) in [("android-platform-tools","adb",Kind.android),("codex","codex",Kind.brewCodex)] {
                guard !found.contains(where: { $0.name == (kind == .android ? token : "Codex") }),
                      fm.isExecutableFile(atPath: prefix + "/bin/brew") else { continue }
                let base = prefix + "/Caskroom/" + token + "/"
                let target = URL(fileURLWithPath: prefix + "/bin/" + bin).resolvingSymlinksInPath().path
                guard target.hasPrefix(base), fm.isExecutableFile(atPath: target),
                      let version = target.dropFirst(base.count).split(separator: "/").first.map(String.init),
                      DotVersion.compare(version, "0") != nil else { continue }
                found.append(Self(kind: kind, prefix: prefix, local: version))
            }
        }
        return found
    }
    private static func json(at path: String) -> [String: Any]? {
        guard let file = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else { return nil }
        defer { try? file.close() }
        guard let bytes = try? file.read(upToCount: 131_073), bytes.count <= 131_072 else { return nil }
        return (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any]
    }
    func latest() async throws -> String {
        let npm = kind == .npmCodex
        let data = try await npm ? PublicUpdateCatalog.read(URL(string: "https://registry.npmjs.org/@openai%2fcodex/latest")!)
                                 : PublicUpdateCatalog.cask(kind == .android ? "android-platform-tools" : "codex")
        guard let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              dict[npm ? "name" : "token"] as? String == (npm ? "@openai/codex" : kind == .android ? "android-platform-tools" : "codex"),
              let v = dict["version"] as? String, DotVersion.compare(v, "0") != nil else { throw AppStoreUpdateUnavailable.invalidResponse }
        return v
    }
}
