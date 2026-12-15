import Foundation

/// F035 · 目录面包屑分段与上溯目标校验（纯模型，不持有报告代次状态）。
///
/// 面包屑只表达从本次所选根目录到当前浏览目录的词法路径；点击上溯前由
/// `ancestorTarget` 完成边界与存在性复核：目标必须是当前目录的祖先或自身、
/// 仍在所选根目录之内、是存在的本地目录。代次（报告是否仍是当前扫描结果）
/// 守卫在页面点击回调里完成，与既有面积图/列表动作共用同一套 `canActOnReport`。
public enum DiskBreadcrumb {
    /// 单个面包屑分段。`path` 为词法标准化后的绝对路径，不做 realpath 解析。
    public struct Segment: Identifiable, Equatable, Sendable {
        public var id: String { path }
        public let label: String
        public let path: String
        public let url: URL
        public let isCurrent: Bool

        public init(label: String, path: String, url: URL, isCurrent: Bool) {
            self.label = label
            self.path = path
            self.url = url
            self.isCurrent = isCurrent
        }
    }

    /// 构造从 `root`（含）到 `current`（含）的分段。`root` 为 nil 时从词法根 `/`
    /// 起分段。当前目录落在所选根之外（边界被越权改动）时退化为只保留当前段。
    public static func segments(root: URL?, current: URL) -> [Segment] {
        let currentURL = current.standardizedFileURL
        let full = currentURL.pathComponents
        var start = 0
        if let root {
            let rootComponents = root.standardizedFileURL.pathComponents
            guard full.starts(with: rootComponents) else {
                return [segment(for: currentURL, isCurrent: true)]
            }
            // 首段从所选根分量开始；URL 仍按完整路径前缀拼装，不丢根之上的分量。
            start = rootComponents.count - 1
        }
        var urls: [URL] = []
        for index in full.indices where index >= start {
            let prefix: String
            if index == 0 {
                prefix = "/"
            } else {
                prefix = "/" + full[1...index].joined(separator: "/")
            }
            urls.append(URL(fileURLWithPath: prefix))
        }
        guard !urls.isEmpty else { return [segment(for: currentURL, isCurrent: true)] }
        return urls.enumerated().map { index, url in
            segment(for: url, isCurrent: index == urls.count - 1)
        }
    }

    /// 校验面包屑上溯目标。返回标准化后的目录 URL；任一项不满足返回 nil：
    /// - 本地文件 URL，原始拼写无 NUL、无 `..` 分量（标准化之前先查）；
    /// - 目标是当前目录的祖先或自身（词法前缀包含）；
    /// - 目标不超出所选根目录边界，跟随符号链接后仍在根内；
    /// - 磁盘上存在且仍是目录；根自身被换成符号链接时拒绝。
    public static func ancestorTarget(current: URL, candidate: URL, root: URL?) -> URL? {
        guard candidate.isFileURL, current.isFileURL else { return nil }

        // 原始拼写先过：NUL、`..` 穿越分量必须在词法标准化之前挡下；
        // standardizedFileURL 会折叠 `..`，事后再查会掩盖穿越。
        guard !candidate.path.utf8.contains(0),
              !current.path.utf8.contains(0),
              !candidate.pathComponents.contains(".."),
              !current.pathComponents.contains("..") else { return nil }

        let currentURL = current.standardizedFileURL
        let candidateURL = candidate.standardizedFileURL
        let currentComponents = currentURL.pathComponents
        let candidateComponents = candidateURL.pathComponents
        // 祖先或自身：目标分量序列必须是当前分量序列的前缀。
        guard currentComponents.starts(with: candidateComponents) else { return nil }

        var resolvedRoot: URL?
        if let root {
            let rootURL = root.standardizedFileURL
            guard root.isFileURL,
                  (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                  candidateComponents.starts(with: rootURL.pathComponents) else { return nil }
            resolvedRoot = rootURL.resolvingSymlinksInPath()
        }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidateURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }

        // 祖先被换成跨根符号链接：解析后的真实位置必须仍在所选根之内。
        let resolvedCandidate = candidateURL.resolvingSymlinksInPath()
        if let resolvedRoot {
            let rootPath = resolvedRoot.path == "/" ? "/" : resolvedRoot.path + "/"
            guard resolvedCandidate.path == resolvedRoot.path || resolvedCandidate.path.hasPrefix(rootPath) else { return nil }
        }
        return candidateURL
    }

    private static func segment(for url: URL, isCurrent: Bool) -> Segment {
        let label = url.path == "/" ? "/" : url.lastPathComponent
        return Segment(label: label, path: url.path, url: url, isCurrent: isCurrent)
    }
}
