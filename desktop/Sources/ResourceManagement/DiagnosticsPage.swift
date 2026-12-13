import AppKit
import ResourceCore
import SwiftUI

/// Renders the last loaded status snapshot. Entering the route starts no work.
struct DiagnosticsPage: View {
    let snapshot: Snapshot?
    let preview: Bool
    let navigate: (DesktopPage) -> Void
    @State private var copyFeedback: String?
    @State private var logFeedback: String?

    var reportText: String? { snapshot?.doctorPreview }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("诊断报告").font(.title2.weight(.semibold))
                    if preview { SampleBadge() }
                }
                Text("报告使用最近加载的状态快照。查看此页不会重新采集、修复或上传数据。")
                    .foregroundStyle(.secondary)
                if let reportText {
                    Text(reportText)
                        .font(.body.monospacedDigit())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                        .accessibilityIdentifier("diagnostics.report")
                    Button("复制报告") {
                        copyFeedback = copyReport(to: .general) ? "报告已复制" : "无法复制报告，请重试。"
                    }
                    .disabled(preview)
                    .accessibilityIdentifier("diagnostics.copy")
                    if let copyFeedback { Text(copyFeedback).foregroundStyle(.secondary) }
                } else {
                    Text("没有状态快照。请前往状态页读取后再查看。")
                        .accessibilityIdentifier("diagnostics.noSnapshot")
                }
                Divider()
                HStack {
                    Button("前往状态") { navigate(.status) }
                    Button("前往分析") { navigate(.disk) }
                }
                .disabled(preview)
                Button("在访达显示操作日志", action: revealLog)
                    .disabled(preview)
                if let logFeedback { Text(logFeedback).foregroundStyle(.secondary) }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    func copyReport(to pasteboard: NSPasteboard) -> Bool {
        guard !preview, let reportText else { return false }
        let item = NSPasteboardItem()
        guard item.setString(reportText, forType: .string) else { return false }
        _ = pasteboard.prepareForNewContents(with: .currentHostOnly)
        return pasteboard.writeObjects([item])
    }

    static func operationsLog(in home: URL) -> URL? {
        let resolvedHome = home.resolvingSymlinksInPath().standardizedFileURL
        let path = resolvedHome.appendingPathComponent("Library/Logs/mole/operations.log")
        guard path.resolvingSymlinksInPath().path.utf8.elementsEqual(path.path.utf8),
              let info = try? path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              info.isRegularFile == true, info.isSymbolicLink == false else { return nil }
        return path
    }

    private func revealLog() {
        guard !preview else { return }
        guard let url = Self.operationsLog(in: FileManager.default.homeDirectoryForCurrentUser) else {
            logFeedback = "没有找到可定位的操作日志。"
            return
        }
        logFeedback = nil
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
