import Foundation

/// 应用包及其内嵌 helper 的只读身份集合：用于把残留匹配从主 Bundle ID/显示名
/// 扩展到应用自己声明的精确 Bundle ID、CFBundleName、可执行文件名与 helper 名称。
public struct AppBundleIdentity: Equatable, Sendable {
    public let bundleIDs: [String]
    /// 仅从应用包内嵌的 helper `.app` 读取到的精确 Bundle ID；用于区分
    /// 主应用与伴随/辅助条目，不按厂商前缀猜测。
    public let helperBundleIDs: [String]
    public let names: [String]
    public let diagnosticNames: [String]

    public init(bundleIDs: [String], names: [String], diagnosticNames: [String],
                helperBundleIDs: [String] = []) {
        self.bundleIDs = bundleIDs
        self.helperBundleIDs = helperBundleIDs
        self.names = names
        self.diagnosticNames = diagnosticNames
    }

    public static func read(appPath: String, fallbackName: String, fallbackBundleID: String?) -> AppBundleIdentity {
        let appURL = URL(fileURLWithPath: appPath)
        var bundleIDs: [String] = []
        var helperBundleIDs: [String] = []
        var names: [String] = []
        var diagnosticNames: [String] = []
        var seenIDs: Set<String> = []
        var seenHelperIDs: Set<String> = []
        var seenNames: Set<String> = []
        var seenDiagnostics: Set<String> = []

        func addID(_ raw: String?) {
            guard let id = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  UninstallAuditSubject.validIdentifier(id) != nil, seenIDs.insert(id).inserted else { return }
            bundleIDs.append(id)
        }
        func addHelperID(_ raw: String?) {
            guard let id = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  UninstallAuditSubject.validIdentifier(id) != nil,
                  seenHelperIDs.insert(id).inserted else { return }
            helperBundleIDs.append(id)
        }
        func addName(_ raw: String?) {
            guard let name = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  UninstallAuditSubject.validEntryBaseName(name) != nil, name.count >= 2,
                  seenNames.insert(name).inserted else { return }
            names.append(name)
        }
        func addDiagnosticPrefix(_ raw: String?) {
            guard let name = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  UninstallAuditSubject.validEntryBaseName(name) != nil, name.count >= 2,
                  seenDiagnostics.insert(name).inserted else { return }
            diagnosticNames.append(name)
        }

        addID(fallbackBundleID)
        addName(fallbackName)
        addName(appURL.deletingPathExtension().lastPathComponent)
        addDiagnosticPrefix(fallbackName)
        addDiagnosticPrefix(appURL.deletingPathExtension().lastPathComponent)

        // 主 Info.plist 与包内 helper .app（Helpers / Frameworks / LoginItems / XPCServices）。
        var directories: [(URL, Int)] = [(appURL.appendingPathComponent("Contents"), 0)]
        var inspectedDirectories = 0
        var inspectedBundles = 0
        var visited: Set<String> = []
        while let (directory, depth) = directories.popLast() {
            guard depth <= 5, inspectedDirectories < 400 else { continue }
            let path = directory.standardizedFileURL.path
            guard visited.insert(path).inserted else { continue }
            inspectedDirectories += 1
            let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
            guard let children = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
            ) else { continue }
            for child in children {
                let values = try? child.resourceValues(forKeys: Set(keys))
                guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
                let name = child.lastPathComponent
                if name.hasSuffix(".app") {
                    guard inspectedBundles < 24 else { continue }
                    inspectedBundles += 1
                    readInfo(child.appendingPathComponent("Contents/Info.plist")) { info in
                        addID(info["CFBundleIdentifier"] as? String)
                        addHelperID(info["CFBundleIdentifier"] as? String)
                        for key in ["CFBundleDisplayName", "CFBundleName", "CFBundleExecutable"] {
                            addName(info[key] as? String)
                            addDiagnosticPrefix(info[key] as? String)
                        }
                    }
                    addName(child.deletingPathExtension().lastPathComponent)
                    addDiagnosticPrefix(child.deletingPathExtension().lastPathComponent)
                    directories.append((child.appendingPathComponent("Contents"), depth + 1))
                    continue
                }
                if depth == 0 && name == "Info.plist" { continue }
                // 只深入结构目录与框架目录，避免遍历资源/语言包。
                let structural = depth == 0 || ["Helpers", "Frameworks", "XPCServices", "LoginItems",
                                                 "Versions", "Library"].contains(name)
                if structural { directories.append((child, depth + 1)) }
            }
        }

        readInfo(appURL.appendingPathComponent("Contents/Info.plist")) { info in
            addID(info["CFBundleIdentifier"] as? String)
            for key in ["CFBundleDisplayName", "CFBundleName", "CFBundleExecutable"] {
                addName(info[key] as? String)
                addDiagnosticPrefix(info[key] as? String)
            }
        }
        return AppBundleIdentity(bundleIDs: bundleIDs, names: names, diagnosticNames: diagnosticNames,
                                 helperBundleIDs: helperBundleIDs)
    }

    private static func readInfo(_ url: URL, _ consume: ([String: Any]) -> Void) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count <= 1_048_576,
              let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let info = object as? [String: Any] else { return }
        consume(info)
    }
}
