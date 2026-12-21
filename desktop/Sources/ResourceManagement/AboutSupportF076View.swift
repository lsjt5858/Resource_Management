import Darwin
import Foundation
import ResourceCore
import SwiftUI

struct AboutBuildF076: Sendable {
    let desktopVersion: String?
    let desktopBuild: String?
    let sourceCLIVersion: String?

    static func read(
        preview: Bool,
        desktopInfo: () -> [String: Any] = { Bundle.main.infoDictionary ?? [:] },
        sourceRoot: () -> URL? = { try? ReadOnlyCLI.locate().root }
    ) -> Self {
        if preview {
            return Self(desktopVersion: "0.1.0", desktopBuild: "1", sourceCLIVersion: "1.2.3")
        }
        let info = desktopInfo()
        return Self(
            desktopVersion: metadataString(info["CFBundleShortVersionString"]),
            desktopBuild: metadataString(info["CFBundleVersion"]),
            sourceCLIVersion: sourceRoot().flatMap { SourceCLIVersionF076.read(in: $0) }
        )
    }

    private static func metadataString(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty, text.utf8.count <= 64,
              !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { return nil }
        return text
    }
}

enum SourceCLIVersionF076 {
    private static let maxSourceBytes = 64 * 1024

    /// Inspect only the source launcher in the checkout selected by the existing CLI locator.
    /// Read a bounded regular file through one descriptor, never execute or source it.
    static func read(in root: URL) -> String? {
        guard root.isFileURL else { return nil }
        let path = root.appendingPathComponent("mole", isDirectory: false)
        let descriptor = path.withUnsafeFileSystemRepresentation { filePath in
            guard let filePath else { return Int32(-1) }
            return Darwin.open(filePath, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard descriptor >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }

        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size > 0, info.st_size <= maxSourceBytes,
              let data = try? file.read(upToCount: maxSourceBytes + 1),
              data.count == info.st_size, let source = String(data: data, encoding: .utf8)
        else { return nil }
        return parse(source)
    }

    static func parse(_ source: String) -> String? {
        let declarations = source.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("VERSION=") }
        guard declarations.count == 1,
              let match = declarations[0].wholeMatch(of: /VERSION="([0-9]+\.[0-9]+\.[0-9]+)"/)
        else { return nil }
        return String(match.1)
    }
}

enum AboutSupportLinkF076: String, CaseIterable {
    case documentation, releases, feedback, license

    var title: String {
        switch self {
        case .documentation: "项目文档"
        case .releases: "Mole CLI 上游发布记录"
        case .feedback: "反馈桌面端问题或建议"
        case .license: "开源许可证（GPL-3.0）"
        }
    }

    var url: URL {
        switch self {
        case .documentation: URL(string: "https://github.com/lsjt5858/Resource_Management/blob/main/README.md")!
        case .releases: URL(string: "https://github.com/tw93/Mole/releases")!
        case .feedback: URL(string: "https://github.com/lsjt5858/Resource_Management/issues")!
        case .license: URL(string: "https://github.com/lsjt5858/Resource_Management/blob/main/LICENSE")!
        }
    }
}

struct AboutSupportF076View: View {
    let preview: Bool
    @State private var liveBuild: AboutBuildF076?
    @StateObject private var updateController = SelfUpdateController.shared

    private var build: AboutBuildF076? {
        preview ? .read(preview: true) : liveBuild
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("关于与支持").font(.title2.weight(.semibold))
                    if preview { SampleBadge() }
                }
                Text("Resource Management · 资源管理").font(.headline)
                Text("独立的本地桌面构建，复用 Mole 开源 CLI 的部分功能。")
                    .foregroundStyle(.secondary)
                buildDetails
                Divider()
                selfUpdateSection
                Divider()
                Text("文档与支持").font(.headline)
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(AboutSupportLinkF076.allCases, id: \.self) { link in
                        Link(link.title, destination: link.url)
                            .accessibilityIdentifier("aboutF076.\(link.rawValue)")
                    }
                }
                .disabled(preview)
                Text("点击链接会在浏览器打开。桌面更新只检查本项目的桌面发布并打开对应发布页，不自动下载或安装更新。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task {
            guard !preview else { return }
            let loaded = await Task.detached(priority: .utility) { AboutBuildF076.read(preview: false) }.value
            if !Task.isCancelled { liveBuild = loaded }
        }
    }

    private var selfUpdateSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("检查更新").font(.headline)
            HStack(spacing: 10) {
                Picker("更新渠道", selection: Binding(
                    get: { preview ? SelfUpdateChannel.stable : updateController.channel },
                    set: { updateController.channel = $0 }
                )) {
                    ForEach(SelfUpdateChannel.allCases) { channel in
                        Text(channel.title).tag(channel)
                    }
                }
                .pickerStyle(.menu)
                .disabled(preview)
                .accessibilityIdentifier("aboutF076.updateChannel")
                Button(updateController.isChecking ? "正在检查…" : "检查更新") {
                    Task { _ = await updateController.check() }
                }
                .controlSize(.small)
                .disabled(preview || updateController.isChecking)
                .accessibilityIdentifier("aboutF076.checkUpdates")
                if !preview, updateController.latestRelease != nil {
                    Button("打开发布页") { _ = updateController.openLatestRelease() }
                        .controlSize(.small)
                        .accessibilityIdentifier("aboutF076.openRelease")
                }
            }
            if preview {
                Text("预览：检查更新只读取上游发布记录，不自动下载或安装。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let result = updateController.result {
                Text(result.title)
                    .font(.caption)
                    .foregroundStyle(result.title.contains("失败") ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("aboutF076.updateResult")
                if case .available(_, let release) = result, !release.notes.isEmpty {
                    Text(release.notes.prefix(300))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                }
            }
            Text("测试版渠道会包含预发布版本；仅打开上游发布页，不自动下载或安装。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var buildDetails: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let build {
                Text("桌面版本：\(build.desktopVersion ?? "未标记")　构建号：\(build.desktopBuild ?? "未标记")")
                    .accessibilityIdentifier("aboutF076.desktopVersion")
                Text("项目内 Mole CLI 源码版本：\(build.sourceCLIVersion ?? "未找到可核验的版本")")
                    .accessibilityIdentifier("aboutF076.sourceVersion")
            } else {
                Text("正在读取本地版本信息…")
            }
            Text("源码版本不代表本机已安装的 CLI 版本。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
